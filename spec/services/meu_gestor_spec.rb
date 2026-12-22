require "rails_helper"

# Meu Gestor (minhasuite/issues#319): o dono conecta com endereço e chave (teste de leitura), a regra de alerta com a
# opção abre o chamado por job (SafeHttp, sombra, nova tentativa só pelo Transient) e o ciente/encerrado vira evento.
# Tudo com endereço de exemplo e chave falsa (repo público).
RSpec.describe "Meu Gestor: alerta vira chamado" do
  include ActiveJob::TestHelper

  let(:base) { "https://gestor.exemplo.com" }
  let(:key) { "svc_chave_de_teste" }
  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, name: "Dona Lu") }
  let(:site) { within(tenant) { create(:site, name: "Loja Centro", timezone: "America/Sao_Paulo") } }
  let(:area) { within(tenant) { create(:area, site: site, name: "Açougue") } }
  let(:device) { within(tenant) { create(:device, site: site, area: area, name: "Freezer 1") } }
  let(:temp) { within(tenant) { create(:point, site: site, device: device, name: "Temperatura", capability: "measure", value: -18, unit: "°C") } }

  def plugin = Integrations::MeuGestorPlugin

  def integration!(**settings)
    within(tenant) do
      site.integrations.create!(driver: "meu_gestor", name: "Meu Gestor", poll_s: 0,
                                settings: { "url" => base, "instance_ref" => "inst-1", "account" => "Mercado" }.merge(settings),
                                credentials: { "api_key" => key }.to_json)
    end
  end

  def rule!(**attrs)
    within(tenant) do
      AlertRule.create!(site: site, point: temp, name: "Freezer quente", operator: "gt", value: "-15", severity: "critical",
                        maintenance_call: true, **attrs)
    end
  end

  def heat! = within(tenant) { temp.update!(value: -8, changed_at: Time.current) && AlertRule.evaluate(temp) }

  def stub_status(status: 200, body: { data: { adopted: true, company: "Mercado Bom Preço" } })
    stub_request(:get, "#{base}/api/v1/maintenance_calls/status").with(headers: { "X-Api-Key" => key })
      .to_return(status: status, body: body.to_json)
  end

  def stub_open(status: 201) = stub_request(:post, "#{base}/api/v1/maintenance_calls").to_return(status: status, body: { data: { id: "c1" } }.to_json)
  def stub_events(status: 200)
    sent = []
    stub_request(:post, "#{base}/api/v1/maintenance_calls/events").with { |r| sent << JSON.parse(r.body) }.to_return(status: status, body: "{}")
    sent
  end
  def gestor_jobs = enqueued_jobs.select { _1["job_class"] == "MeuGestorCallJob" }

  before { allow(SafeHttp).to receive(:check!).and_return("203.0.113.7") }

  around { |ex| travel_to(Time.zone.parse("2026-12-21 10:20")) { ex.run } }

  describe "conectar" do
    it "testa a leitura, guarda a chave cifrada e gera o instance_ref; https e chave obrigatórios" do
      stub_status
      o = within(tenant) { plugin.setup(site, ActionController::Parameters.new(url: "#{base}/", api_key: key)) }
      expect(o.to).to eq(:connect)
      expect(o.notice).to include("Mercado Bom Preço")
      i = o.integration.reload
      expect(i).to have_attributes(status: "ok", account: "Mercado Bom Preço")
      expect(i.settings["url"]).to eq(base)
      expect(i.settings["instance_ref"]).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
      expect(i.settings.to_json).not_to include(key)
      expect(i.secrets["api_key"]).to eq(key)
      expect(Integration.connection.select_value("SELECT credentials FROM integrations WHERE id = '#{i.id}'")).not_to include(key)

      ref = i.settings["instance_ref"]
      within(tenant) { plugin.login(i, ActionController::Parameters.new(url: "", api_key: "")) }
      expect(i.reload.settings["instance_ref"]).to eq(ref) # editar sem mudar a chave mantém a guardada e o ref

      o = within(tenant) { plugin.setup(site, ActionController::Parameters.new(url: "http://gestor.exemplo.com", api_key: key)) }
      expect([ o.to, o.alert ]).to eq([ :form, I18n.t("meu_gestor.errors.need_https") ])
      o = within(tenant) { plugin.setup(site, ActionController::Parameters.new(url: base, api_key: "")) }
      expect(o.alert).to eq(I18n.t("meu_gestor.errors.need_key"))
    end

    it "erro legível para 403 (sem permissão) e 404 (fluxo não adotado), sem a chave nem o corpo" do
      { 403 => "meu_gestor.errors.forbidden", 404 => "meu_gestor.errors.not_found", 401 => "meu_gestor.errors.unauthorized" }.each do |status, msg|
        stub_status(status: status, body: { error: { message: "corpo do gestor" } })
        o = within(tenant) { plugin.setup(site, ActionController::Parameters.new(url: base, api_key: key)) }
        expect(o.to).to eq(:form)
        expect(o.alert).to include(I18n.t(msg))
        expect(o.alert).not_to include(key, "corpo do gestor")
      end
      expect(within(tenant) { Integration.where(driver: "meu_gestor").count }).to eq(0)
    end
  end

  describe "envio pelo job" do
    it "alerta aberto enfileira um chamado com ref, textos, local, aparelho, gravidade e a hora no fuso do local" do
      integration!
      rule!
      req = stub_open
      heat!
      expect(gestor_jobs.size).to eq(1)
      perform_enqueued_jobs(only: MeuGestorCallJob)

      alert = within(tenant) { Alert.sole }
      expect(req.with { |r|
        b = JSON.parse(r.body)
        r.headers["X-Api-Key"] == key &&
          b == { "ref" => "ma:inst-1:#{alert.id}", "title" => "Freezer quente", "description" => b["description"], "local" => "Loja Centro · Açougue",
                 "device" => "Freezer 1 · Temperatura", "severity" => "critical", "opened_at" => "2026-12-21T10:20:00-03:00" } &&
          b["description"].include?("Temperatura")
      }).to have_been_made.once
      expect(within(tenant) { Integration.find_by!(driver: "meu_gestor").status }).to eq("ok")
    end

    it "regra sem a opção ou local sem a integração não envia nada" do
      rule!(maintenance_call: false)
      integration!
      heat!
      expect(gestor_jobs).to be_empty

      within(tenant) { Integration.delete_all && Alert.delete_all && AlertRule.delete_all }
      rule!
      heat!
      expect(gestor_jobs).to be_empty
    end

    it "local em sombra não envia (Shadow.block!) e fica registrado" do
      integration!
      rule!
      within(tenant) { site.update!(shadow: true) }
      heat!
      perform_enqueued_jobs(only: MeuGestorCallJob)
      expect(a_request(:any, /gestor\.exemplo\.com/)).not_to have_been_made
      expect(within(tenant) { ShadowAction.where(action: "blocked").pluck(:title) }).to include(a_string_including("Meu Gestor"))
    end

    it "5xx repete pelo Transient; 403 e 404 não repetem e marcam Com erro sem corpo nem chave" do
      integration!
      rule!
      stub_open(status: 503)
      heat!
      alert_id = within(tenant) { Alert.sole.id }
      clear_enqueued_jobs
      MeuGestorCallJob.perform_now(alert_id, "open")
      expect(gestor_jobs.size).to eq(1) # nova tentativa agendada
      expect(gestor_jobs.first["arguments"]).to eq([ alert_id, "open", 2 ])

      [ 403, 404 ].each do |status|
        clear_enqueued_jobs
        stub_request(:post, "#{base}/api/v1/maintenance_calls").to_return(status: status, body: { error: { message: "corpo #{key}" } }.to_json)
        MeuGestorCallJob.perform_now(alert_id, "open")
        expect(gestor_jobs).to be_empty
        i = within(tenant) { Integration.find_by!(driver: "meu_gestor") }
        expect(i.status).to eq("error")
        expect(i.last_error).not_to include(key, "corpo")
      end
    end

    it "conexão que nem abriu repete; esgotadas as tentativas, marca Com erro" do
      integration!
      rule!
      heat!
      alert_id = within(tenant) { Alert.sole.id }
      stub_request(:post, "#{base}/api/v1/maintenance_calls").to_raise(Net::OpenTimeout)
      clear_enqueued_jobs
      MeuGestorCallJob.perform_now(alert_id, "open", 3)
      expect(gestor_jobs.size).to eq(1)
      clear_enqueued_jobs
      MeuGestorCallJob.perform_now(alert_id, "open", 4)
      expect(gestor_jobs).to be_empty
      expect(within(tenant) { Integration.find_by!(driver: "meu_gestor").status }).to eq("error")
    end

    it "Gestor fora do ar não atrasa nem cala o aviso do alerta" do
      integration!
      rule!
      stub_open(status: 503)
      heat!
      expect(within(tenant) { Notification.where(kind: "alerta").count }).to eq(1)
    end
  end

  describe "ciente e encerrado" do
    before do
      integration!
      stub_open
    end

    it "ciente manda o evento ack com o nome; na regra sem auto_resolve vai só o ciente" do
      events = stub_events
      rule!(auto_resolve: false)
      heat!
      alert = within(tenant) { Alert.sole }
      within(tenant) { alert.ack!(owner) }
      perform_enqueued_jobs(only: MeuGestorCallJob)
      expect(events).to eq([ { "ref" => "ma:inst-1:#{alert.id}", "event" => "ack", "by" => "Dona Lu" } ])
    end

    it "encerrado sem ciente manda resolved; ref desconhecida (404) não repete nem marca erro" do
      events = stub_events(status: 404)
      rule!
      heat!
      alert = within(tenant) { Alert.sole }
      within(tenant) { temp.update!(value: -20) && AlertRule.evaluate(temp) }
      expect(alert.reload.resolved_at).to be_present
      perform_enqueued_jobs(only: MeuGestorCallJob)
      expect(events).to eq([ { "ref" => "ma:inst-1:#{alert.id}", "event" => "resolved" } ])
      expect(gestor_jobs).to be_empty
      expect(within(tenant) { Integration.find_by!(driver: "meu_gestor").status }).to eq("ok")
    end
  end
end
