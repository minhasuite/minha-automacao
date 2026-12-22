require "rails_helper"

# Canal "Minha Eva" (minhasuite/issues#322): ligar por código (POST /api/v1/instalacoes) e o aviso como evento
# (POST /api/v1/eventos) pelo EvaEventJob. Nada sai para a Eva de verdade: WebMock em tudo.
RSpec.describe Integrations::EvaPlugin do
  include ActiveJob::TestHelper

  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:eva) { "https://eva.minhasuite.com" }
  let(:conta) { "7b1f3c2e-0d4a-4b8e-9c1a-2f3e4d5c6b7a" }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before { allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ]) }

  def form(h) = ActionController::Parameters.new(h)
  def created = { status: 201, body: { data: { chave: "eva_SEGREDO123", conta: conta, produto: "minha-automacao" } }.to_json, headers: { "Content-Type" => "application/json" } }

  def with_env(values)
    old = values.keys.to_h { |k| [ k, ENV[k] ] }
    values.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def linked
    stub_request(:post, "#{eva}/api/v1/instalacoes").to_return(created)
    Current.user = owner
    described_class.setup(site, form(codigo: "abc234"))
    site.integrations.find_by!(driver: "eva")
  ensure
    Current.user = nil
  end

  def notification(**opts)
    Notification.create!(kind: "aviso", title: "Portão aberto", body: "Há 10 min", data: { "site_id" => site.id }.merge(opts.delete(:data) || {}), **opts)
  end

  describe "ligar por código" do
    it "troca o código pela chave e pela conta, guardadas cifradas; o código não fica" do
      req = stub_request(:post, "#{eva}/api/v1/instalacoes").with(body: { codigo: "ABC234" }.to_json).to_return(created)
      Current.user = owner
      o = described_class.setup(site, form(codigo: " abc-234 "))
      Current.user = nil

      expect(req).to have_been_requested
      expect(a_request(:post, "#{eva}/api/v1/instalacoes").with { |r| r.headers.keys.none? { |h| h.casecmp?("X-Api-Key") } }).to have_been_made
      expect(o.to).to eq(:index)
      expect(o.notice).to include("Minha Eva ligada")
      i = site.integrations.find_by!(driver: "eva")
      expect(i).to have_attributes(status: "ok", poll_s: 0)
      expect(i.secrets).to eq("chave" => "eva_SEGREDO123", "conta" => conta)
      raw = i.read_attribute_before_type_cast(:credentials)
      expect(raw).not_to include("eva_SEGREDO123")
      expect(raw).not_to include(conta)
      expect(i.settings.to_json).not_to include("ABC234")
      expect(i.settings["user_id"]).to eq(owner.id)
      expect(Notifier.channel_choices(site)).to include([ "messenger:#{i.id}", "Minha Eva: Minha Eva" ])
    end

    it "MINHA_EVA_URL troca o endereço da Eva" do
      req = stub_request(:post, "https://eva.exemplo.com.br/api/v1/instalacoes").to_return(created)
      with_env("MINHA_EVA_URL" => "https://eva.exemplo.com.br/") { described_class.setup(site, form(codigo: "ABC234")) }
      expect(req).to have_been_requested
    end

    it "código recusado (422): uma mensagem só e nada gravado" do
      stub_request(:post, "#{eva}/api/v1/instalacoes").to_return(status: 422, body: { error: { code: "codigo_invalido", message: "x" } }.to_json)
      o = described_class.setup(site, form(codigo: "ABC234"))
      expect(o.to).to eq(:form)
      expect(o.alert).to eq("Código inválido ou vencido. Gere outro na Minha Eva.")
      expect(site.integrations.where(driver: "eva")).to be_empty
    end

    it "código fora do formato nem sai para a Eva" do
      expect(described_class.setup(site, form(codigo: "12")).alert).to include("6 caracteres")
      expect(a_request(:any, /eva/)).not_to have_been_made
    end

    it "sem rede, 5xx ou 429: tente de novo" do
      stub_request(:post, "#{eva}/api/v1/instalacoes").to_raise(SocketError.new("sem rede")).then
                                                      .to_return(status: 503).then.to_return(status: 429).then.to_return(status: 201, body: "{}")
      4.times do
        o = described_class.setup(site, form(codigo: "ABC234"))
        expect(o.alert).to eq("Não deu para falar com a Minha Eva. Tente de novo.")
      end
      expect(site.integrations.where(driver: "eva")).to be_empty
    end

    it "Reconfigurar com código novo troca a chave; recusado volta ao passo de login sem mexer na guardada" do
      i = linked
      stub_request(:post, "#{eva}/api/v1/instalacoes").to_return(status: 422)
      o = described_class.login(i, form(codigo: "ZZZ999"))
      expect(o).to have_attributes(to: :connect, integration: i)
      expect(i.reload.secrets["chave"]).to eq("eva_SEGREDO123")

      stub_request(:post, "#{eva}/api/v1/instalacoes").to_return(status: 201, body: { data: { chave: "eva_NOVA", conta: conta } }.to_json)
      described_class.login(i, form(codigo: "ZZZ999"))
      expect(i.reload.secrets["chave"]).to eq("eva_NOVA")
    end

    it "ligar e desligar é do dono e do administrador" do
      expect(described_class.manage_action).to eq(:admin)
      expect(Integrations::TelegramPlugin.manage_action).to eq(:manage)
    end
  end

  describe "aviso pelo canal" do
    it "send_message só enfileira o job com os ids, nunca o conteúdo" do
      i = linked
      n = notification
      expect { Notifier::Channels::Messenger.deliver("messenger:#{i.id}", [ n ]) }.to have_enqueued_job(EvaEventJob).with(i.id, n.id)
      expect(a_request(:post, "#{eva}/api/v1/eventos")).not_to have_been_made
      args = enqueued_jobs.find { |j| j["job_class"] == "EvaEventJob" }["arguments"].to_json
      expect(args).not_to include("Portão", "10 min")
    end

    it "Notifier.deliver! pelo canal leva o evento à Eva com a chave no cabeçalho" do
      i = linked
      req = stub_request(:post, "#{eva}/api/v1/eventos").with(headers: { "X-Api-Key" => "eva_SEGREDO123" }).to_return(status: 202, body: { data: { status: "criado" } }.to_json)
      perform_enqueued_jobs { Notifier.deliver!([ "messenger:#{i.id}" ], kind: "aviso", title: "Portão aberto", body: "Há 10 min") }
      expect(req).to have_been_requested
    end

    it "corpo do evento: chave ma:<id>, assunto, urgência normal, título e texto cortados, conta, sem imagem nem botões" do
      i = linked
      n = notification(title: "T" * 150, body: "B" * 600, data: { "actions" => [ { "id" => "ok", "title" => "Ok" } ], "image_url" => "https://x.com/a.jpg" })
      body = nil
      stub_request(:post, "#{eva}/api/v1/eventos").to_return { |r| body = JSON.parse(r.body); { status: 202 } }
      EvaEventJob.perform_now(i.id, n.id)
      expect(body.keys).to match_array(%w[chave assunto urgencia titulo texto conta])
      expect(body).to include("chave" => "ma:#{n.id}", "assunto" => "aviso", "urgencia" => "normal", "conta" => conta)
      expect(body["titulo"].size).to eq(120)
      expect(body["texto"].size).to eq(500)
      expect(body["assunto"]).to match(described_class::SUBJECT)
    end

    it "sem corpo, o texto é o título" do
      expect(described_class.event(linked, notification(body: nil))[:texto]).to eq("Portão aberto")
    end

    it "urgência: alta para alerta e aviso crítico; normal no resto" do
      expect(described_class.urgency(notification(kind: "alerta", data: { "priority" => "high" }))).to eq("alta")
      expect(described_class.urgency(notification(data: { "alert_id" => SecureRandom.uuid }))).to eq("alta")
      expect(described_class.urgency(notification(data: { "priority" => "critical" }))).to eq("alta")
      expect(described_class.urgency(notification(data: { "priority" => "high" }))).to eq("normal")
      expect(described_class.urgency(notification(kind: "automacao"))).to eq("normal")
      expect(described_class.subject(notification(kind: "resumo_diario"))).to eq("resumo_diario")
    end

    describe "link" do
      it "endereço da instalação sob minhasuite.com (APP_HOST ou túnel da central): link absoluto https da tela" do
        i = linked
        n = notification(data: { "url" => "/paineis/1" })
        with_env("APP_HOST" => "casa-silva.minhasuite.com") { expect(described_class.event(i, n)[:link]).to eq("https://casa-silva.minhasuite.com/paineis/1") }

        RemoteAccess.save!(tenant, "provider" => "central", "enabled" => true, "url" => "https://ma-silva.minhasuite.com")
        expect(described_class.event(i.reload, n)[:link]).to eq("https://ma-silva.minhasuite.com/paineis/1")
        expect(described_class.event(i, notification(data: { "url" => "https://eva.minhasuite.com/avisos" }))[:link]).to eq("https://eva.minhasuite.com/avisos")
      end

      it "fora de minhasuite.com: sem link (nunca um que a Eva recuse)" do
        i = linked
        n = notification(data: { "url" => "/paineis/1" })
        expect(described_class.event(i, n)).not_to have_key(:link) # APP_HOST dos specs = localhost:4121
        with_env("APP_HOST" => "192.168.0.10") { expect(described_class.event(i, n)).not_to have_key(:link) }
        RemoteAccess.save!(tenant, "provider" => "cloudflare", "enabled" => true, "url" => "https://casa.exemplo.com")
        expect(described_class.event(i.reload, n)).not_to have_key(:link)
        RemoteAccess.save!(tenant, "provider" => "central", "enabled" => false, "url" => "https://ma-silva.minhasuite.com")
        expect(described_class.event(i.reload, n)).not_to have_key(:link)
        expect(described_class.event(i, notification(data: { "url" => "https://minhasuite.com.golpe.io/x" }))).not_to have_key(:link)
        expect(described_class.event(i, notification(data: { "url" => "http://ma-silva.minhasuite.com/x" }))).not_to have_key(:link)
        expect(described_class.event(i, notification(data: { "url" => "https://user:x@ma-silva.minhasuite.com/x" }))).not_to have_key(:link)
        expect(described_class.event(i, notification(data: { "url" => "https://ma-silva.minhasuite.com/#{"a" * 500}" }))).not_to have_key(:link)
      end
    end

    it "5xx, 429 e rede: nova tentativa com espera; o conteúdo não vai para o log" do
      i = linked
      n = notification
      stub_request(:post, "#{eva}/api/v1/eventos").to_return(status: 503).then.to_return(status: 429).then.to_raise(SocketError.new("sem rede")).then.to_return(status: 202)
      logs = []
      allow(Rails.logger).to receive(:warn) { |m| logs << m }

      3.times do |k|
        clear_enqueued_jobs
        EvaEventJob.perform_now(i.id, n.id)
        expect(enqueued_jobs.map { |j| j["job_class"] }).to eq([ "EvaEventJob" ]), "tentativa #{k + 1} devia voltar para a fila"
      end
      clear_enqueued_jobs
      EvaEventJob.perform_now(i.id, n.id)
      expect(enqueued_jobs).to be_empty
      expect(a_request(:post, "#{eva}/api/v1/eventos")).to have_been_made.times(4)
      expect(logs.join).not_to include("Portão", "10 min")
    end

    it "desiste depois das tentativas e marca a integração, sem o conteúdo" do
      i = linked
      n = notification
      stub_request(:post, "#{eva}/api/v1/eventos").to_return(status: 503)
      perform_enqueued_jobs { EvaEventJob.perform_later(i.id, n.id) }
      expect(a_request(:post, "#{eva}/api/v1/eventos")).to have_been_made.times(4)
      expect(i.reload).to have_attributes(status: "error")
      expect(i.last_error).not_to include("Portão")
    end

    it "401/403: integração com erro de credencial e sem nova tentativa" do
      [ 401, 403 ].each do |status|
        i = linked
        stub_request(:post, "#{eva}/api/v1/eventos").to_return(status: status)
        clear_enqueued_jobs
        EvaEventJob.perform_now(i.id, notification.id)
        expect(enqueued_jobs).to be_empty
        expect(i.reload).to have_attributes(status: "error")
        expect(i.auth_error?).to be(true)
        expect(i.last_error).to include("Reconfigurar")

        described_class.sync!(i)
        expect(i.reload.status).to eq("error")
        i.destroy!
      end
    end

    it "enviado de novo com sucesso, a integração volta a ficar ok" do
      i = linked
      i.error!("antes")
      stub_request(:post, "#{eva}/api/v1/eventos").to_return(status: 202)
      EvaEventJob.perform_now(i.id, notification.id)
      expect(i.reload.status).to eq("ok")
    end
  end
end
