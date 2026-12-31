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

  # A volta (minhasuite/issues#327): o MeuGestorLookupJob pergunta ao Gestor a situação dos chamados e o concluído
  # ou cancelado lá dá ciente e fecha o alerta aqui, sem devolver evento.
  describe "a volta: chamado concluído ou cancelado no Gestor" do
    let(:lookup_url) { "#{base}/api/v1/maintenance_calls/lookup" }

    # situações: { alert_id => { closed:, outcome:, closed_by: } }; ref fora do hash = Gestor não conhece.
    def stub_lookup(states = {}, status: 200, api_key: key)
      asked = []
      stub_request(:post, lookup_url).with(headers: { "X-Api-Key" => api_key }).to_return do |r|
        refs = JSON.parse(r.body)["refs"]
        asked << refs
        data = refs.filter_map do |ref|
          st = states[ref.split(":").last] or next
          { ref: ref, phase: { key: "x", name: "X" }, closed: st[:closed], outcome: st[:outcome], closed_at: Time.current.iso8601,
            closed_by: st[:closed_by] }
        end
        { status: status, body: (status == 200 ? { data: data } : { error: { message: "corpo do gestor #{api_key}" } }).to_json }
      end
      asked
    end

    def open_alert!(**rule_attrs)
      integration!
      stub_open
      rule!(**rule_attrs)
      heat!
      perform_enqueued_jobs(only: MeuGestorCallJob)
      clear_enqueued_jobs
      within(tenant) { Alert.sole }
    end

    it "concluído fecha com ciente e a origem, para o escalonamento e não devolve evento; gatilhos continuam" do
      alert = open_alert!
      asked = stub_lookup({ alert.id => { closed: true, outcome: "done", closed_by: "Seu Zé" } })
      events = stub_events
      allow(Automations::Triggers).to receive(:alert).and_call_original

      travel 5.minutes
      MeuGestorLookupJob.perform_now
      alert.reload
      expect(asked).to eq([ [ "ma:inst-1:#{alert.id}" ] ])
      expect(alert).to have_attributes(closed_source: "meu_gestor", closed_outcome: "done", closed_by_name: "Seu Zé", acked_by_id: nil)
      expect(alert.resolved_at).to be_present
      expect(alert.acked_at).to eq(alert.resolved_at)
      expect(alert.acked_here?).to be(false)

      expect(gestor_jobs).to be_empty
      perform_enqueued_jobs(only: MeuGestorCallJob)
      expect(events).to be_empty
      expect(a_request(:post, "#{base}/api/v1/maintenance_calls/events")).not_to have_been_made
      expect(Automations::Triggers).to have_received(:alert).with(alert, "ack")
      expect(Automations::Triggers).to have_received(:alert).with(alert, "resolve")

      expect { within(tenant) { alert.step!(alert.level) } }.not_to change { within(tenant) { Notification.count } }
      expect(within(tenant) { Integration.find_by!(driver: "meu_gestor").status }).to eq("ok")

      MeuGestorLookupJob.perform_now # sem alerta ativo elegível, não chama o Gestor
      expect(asked.size).to eq(1)
    end

    it "cancelado num alerta que já tinha ciente aqui (auto_resolve) mantém quem deu ciente e só fecha" do
      alert = open_alert!(auto_resolve: true)
      stub_events
      within(tenant) { alert.ack!(owner) }
      acked_at = alert.reload.acked_at
      expect(alert.resolved_at).to be_nil
      perform_enqueued_jobs(only: MeuGestorCallJob)
      clear_enqueued_jobs

      stub_lookup({ alert.id => { closed: true, outcome: "cancelled", closed_by: nil } })
      travel 5.minutes
      MeuGestorLookupJob.perform_now
      alert.reload
      expect(alert).to have_attributes(acked_by_id: owner.id, acked_at: acked_at, closed_source: "meu_gestor",
                                       closed_outcome: "cancelled", closed_by_name: nil)
      expect(alert.resolved_at).to be > acked_at
      expect(alert.acked_here?).to be(true)
      expect(gestor_jobs).to be_empty
    end

    it "chamado aberto ou desconhecido não muda nada" do
      alert = open_alert!
      stub_lookup({ alert.id => { closed: false, outcome: nil } })
      MeuGestorLookupJob.perform_now
      expect(alert.reload).to have_attributes(resolved_at: nil, acked_at: nil, closed_source: nil)

      stub_lookup({})
      MeuGestorLookupJob.perform_now
      expect(alert.reload.resolved_at).to be_nil
    end

    it "não pisa no fechamento feito aqui durante a consulta" do
      alert = open_alert!
      within(tenant) { Alert.where(id: alert.id).update_all(resolved_at: 1.minute.ago) }
      expect(within(tenant) { alert.close_from_gestor!(outcome: "done", by: "Seu Zé") }).to be(false)
      expect(alert.reload.closed_source).to be_nil
    end

    it "local em sombra ou sem a integração não consulta; lotes de até 100 refs" do
      alert = open_alert!
      asked = stub_lookup
      within(tenant) { site.update!(shadow: true) }
      MeuGestorLookupJob.perform_now
      within(tenant) { site.update!(shadow: false) && tenant.update!(settings: tenant.settings.merge("shadow" => true)) }
      MeuGestorLookupJob.perform_now
      expect(asked).to be_empty

      within(tenant) { tenant.update!(settings: tenant.settings.except("shadow")) }
      within(tenant) do
        rule = AlertRule.create!(site: site, point: temp, name: "Freezer muito quente", operator: "gt", value: "-10", maintenance_call: true)
        rule.alerts.active.first || Alert.create!(site: site, alert_rule: rule, point: temp, opened_at: Time.current)
      end
      stub_const("MeuGestorLookupJob::BATCH", 1)
      MeuGestorLookupJob.perform_now
      expect(asked.size).to eq(2)
      expect(asked.flatten.size).to eq(2)

      asked.clear
      within(tenant) { Integration.delete_all }
      MeuGestorLookupJob.perform_now
      expect(asked).to be_empty
    end

    it "503 não marca erro nem reenfileira; 401 marca erro sem corpo nem chave e o outro local segue" do
      alert = open_alert!
      stub_lookup(status: 503)
      MeuGestorLookupJob.perform_now
      expect(enqueued_jobs.select { _1["job_class"] == "MeuGestorLookupJob" }).to be_empty
      expect(within(tenant) { Integration.find_by!(driver: "meu_gestor").status }).to eq("ok")
      expect(alert.reload.resolved_at).to be_nil

      # Segundo local, com outra chave, que o Gestor aceita.
      other_key = "svc_outra_chave_de_teste"
      other = within(tenant) { create(:site, name: "Loja Norte") }
      other_point = within(tenant) { create(:point, site: other, device: create(:device, site: other, name: "Freezer 2"), name: "Temperatura", capability: "measure", value: -8) }
      other_alert = within(tenant) do
        other.integrations.create!(driver: "meu_gestor", name: "Meu Gestor", poll_s: 0,
                                   settings: { "url" => base, "instance_ref" => "inst-2" }, credentials: { "api_key" => other_key }.to_json)
        rule = AlertRule.create!(site: other, point: other_point, name: "Freezer 2 quente", operator: "gt", value: "-15", maintenance_call: true)
        rule.alerts.active.first || Alert.create!(site: other, alert_rule: rule, point: other_point, opened_at: Time.current)
      end
      stub_lookup(status: 401)
      stub_lookup({ other_alert.id => { closed: true, outcome: "done", closed_by: "Bia" } }, api_key: other_key)
      within(tenant) { other.integrations.sole.error!("antes") }

      MeuGestorLookupJob.perform_now
      first = within(tenant) { site.integrations.sole }
      expect(first.status).to eq("error")
      expect(first.last_error).to eq(I18n.t("meu_gestor.errors.unauthorized"))
      expect(first.last_error).not_to include(key, "corpo")
      expect(other_alert.reload).to have_attributes(closed_source: "meu_gestor", closed_by_name: "Bia")
      expect(within(tenant) { other.integrations.sole.status }).to eq("ok") # sucesso tira o "Com erro"
      expect(alert.reload.resolved_at).to be_nil
    end
  end
end
