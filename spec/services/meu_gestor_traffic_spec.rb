require "rails_helper"

# Meu Gestor · Movimento da loja (minhasuite/issues#325): a câmera da porta conta as entradas no banco (FootTrafficHour)
# e, de hora em hora, o MA manda ao Gestor as horas fechadas. Endereço de exemplo e chave falsa (repo público).
RSpec.describe "Meu Gestor: movimento da loja" do
  include ActiveJob::TestHelper

  let(:base) { "https://gestor.exemplo.com" }
  let(:key) { "svc_chave_de_teste" }
  let(:store_id) { "8b0c7a52-1f7e-4b55-9a51-0c3c4cfa2a10" }
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site, name: "Loja Centro", timezone: "America/Sao_Paulo") } }
  let(:camera) { within(tenant) { create(:device, site: site, name: "Câmera da porta") } }
  let(:line) { within(tenant) { create(:point, site: site, device: camera, name: "Linha", capability: "motion", value: false, quality: "good", address: { "onvif" => "line" }) } }
  let(:person) { within(tenant) { create(:point, site: site, device: camera, name: "Pessoa · Porta", capability: "motion", value: false, quality: "good", address: { "dvr_event" => "person", "channel" => 1 }) } }
  let(:motion) { within(tenant) { create(:point, site: site, device: camera, name: "Movimento", capability: "motion", value: false, quality: "good", address: { "onvif" => "motion" }) } }
  let(:vehicle) { within(tenant) { create(:point, site: site, device: camera, name: "Veículo", capability: "motion", value: false, quality: "good", address: { "onvif" => "vehicle" }) } }
  let(:counter) do
    within(tenant) do
      HelperTypes.build(site, HelperTypes::Counter).tap { |p| p.update!(name: "Entradas", data_type: "integer", value: 0, quality: "good") }
    end
  end

  def plugin = Integrations::MeuGestorTrafficPlugin
  def params(**h) = ActionController::Parameters.new(h)

  def integration!(**settings)
    within(tenant) do
      site.integrations.create!(driver: "meu_gestor_traffic", name: "Meu Gestor · Movimento da loja", poll_s: 0,
                                settings: { "url" => base, "store_id" => store_id, "store_name" => "Centro", "point_ids" => [ line.id ],
                                            "counting_since" => "2026-12-20T00:00:00-03:00" }.merge(settings),
                                credentials: { "api_key" => key }.to_json)
    end
  end

  def stub_stores(status: 200, data: [ { id: store_id, name: "Centro", city: "Fortaleza", members: 3 } ])
    stub_request(:get, "#{base}/api/v1/stores").with(headers: { "X-Api-Key" => key }).to_return(status: status, body: { data: data }.to_json)
  end

  def stub_post(status: 201)
    sent = []
    stub = stub_request(:post, "#{base}/api/v1/foot_traffic").with(headers: { "X-Api-Key" => key }) { |r| sent << JSON.parse(r.body) }
    stub.to_return(status: status, body: { data: { saved: 1 } }.to_json)
    sent
  end

  def hours(i) = within(tenant) { FootTrafficHour.where(integration_id: i.id).order(:starts_at).pluck(:starts_at, :entries) }

  before { allow(SafeHttp).to receive(:check!).and_return("203.0.113.7") }

  around { |ex| travel_to(Time.zone.parse("2026-12-21 10:20")) { ex.run } }

  describe "contagem" do
    it "subida falso → verdadeiro conta 1, na hora do fuso do local, no banco; valor que volta com a conexão não conta" do
      i = integration!
      within(tenant) do
        line.report!(true)
        line.report!(false)
        line.report!(true)
        line.report!(true) # sem mudança: não conta
        line.update!(quality: "unavailable", value: false)
        line.report!(true, quality: "good") # voltou junto com a conexão
      end
      expect(hours(i)).to eq([ [ Time.zone.parse("2026-12-21 10:00"), 2 ] ])
    end

    it "contador conta o incremento; decremento e zerar não; ponto não escolhido não conta" do
      i = integration!("point_ids" => [ counter.id ])
      within(tenant) do
        counter.report!(3)
        counter.report!(1)
        counter.report!(2)
        person.report!(true)
      end
      expect(hours(i)).to eq([ [ Time.zone.parse("2026-12-21 10:00"), 4 ] ])
    end

    it "classifica os pontos: linha, pessoa (ONVIF e DVR), contador e movimento; veículo fica de fora" do
      expect([ line, person, counter, motion, vehicle ].map { FootTraffic.kind(_1) }).to eq(%w[line person counter motion] + [ nil ])
      list = within(tenant) { FootTraffic.candidates(site).map { |p, k| [ p.id, k ] } }
      expect(list).to eq([ [ line.id, "line" ], [ person.id, "person" ], [ counter.id, "counter" ], [ motion.id, "motion" ] ])
    end

    it "a contagem sai com a integração, entra no zerar e no exportar" do
      i = integration!
      within(tenant) { line.report!(true) }
      export = Accounts::ExportData.call(tenant, create(:user, tenant: tenant))
      expect(export[:foot_traffic_hours].map { _1["entries"] }).to eq([ 1 ])
      expect(Accounts::WipeData::MODELS).to include(FootTrafficHour)
      within(tenant) { i.destroy! }
      expect(within(tenant) { FootTrafficHour.count }).to eq(0)
    end
  end

  describe "conectar" do
    it "endereço já vem o do Meu Gestor, lê as lojas e guarda a chave cifrada; escolher loja e pontos" do
      stub_request(:get, "https://meugestor.minhasuite.com/api/v1/stores").to_return(status: 200, body: { data: [ { id: store_id, name: "Centro" } ] }.to_json)
      o = within(tenant) { plugin.setup(site, params(url: "", api_key: key)) }
      expect(o.to).to eq(:connect)
      i = o.integration.reload
      expect(i.settings).to include("url" => plugin::DEFAULT_URL, "stores" => [ { "id" => store_id, "name" => "Centro" } ])
      expect(i.settings.to_json).not_to include(key)
      expect(i.settings["store_id"]).to be_nil
      expect(Integration.connection.select_value("SELECT credentials FROM integrations WHERE id = '#{i.id}'")).not_to include(key)

      o = within(tenant) { plugin.login(i, params(url: "", api_key: "", store_id: "outra", point_ids: [ "" ])) }
      expect(o.alert).to eq(I18n.t("meu_gestor_traffic.errors.store"))

      o = within(tenant) { plugin.login(i.reload, params(url: "", api_key: "", store_id: store_id, point_ids: [ "", line.id, vehicle.id, SecureRandom.uuid ])) }
      expect(o.notice).to eq(I18n.t("meu_gestor_traffic.flash.saved"))
      expect(i.reload.settings).to include("store_id" => store_id, "store_name" => "Centro", "point_ids" => [ line.id ])
      expect(i.settings["counting_since"]).to be_present
    end

    it "lista vazia de lojas e chave sem o escopo dão o recado" do
      stub_stores(data: [])
      o = within(tenant) { plugin.setup(site, params(url: base, api_key: key)) }
      expect(o.integration.settings["stores"]).to eq([])
      stub_stores(status: 403)
      o = within(tenant) { plugin.setup(site, params(url: base, api_key: key)) }
      expect([ o.to, o.alert ]).to eq([ :form, I18n.t("meu_gestor_traffic.flash.test_failed", error: I18n.t("meu_gestor_traffic.errors.forbidden")) ])
      expect(o.alert).not_to include(key)
    end
  end

  describe "envio" do
    it "manda as horas fechadas desde o começo da contagem, uma por hora com zero, no fuso do local" do
      i = integration!("counting_since" => "2026-12-21T07:40:00-03:00")
      within(tenant) do
        FootTrafficHour.add!(i, Time.zone.parse("2026-12-21 08:00"), 5)
        FootTrafficHour.add!(i, Time.zone.parse("2026-12-21 10:00"), 9) # hora aberta: não vai
      end
      sent = stub_post
      MeuGestorTrafficJob.perform_now(i.id)
      expect(sent.size).to eq(1)
      expect(sent.first["store_id"]).to eq(store_id)
      expect(sent.first["hours"]).to eq([ { "starts_at" => "2026-12-21T07:00:00-03:00", "entries" => 0 },
                                          { "starts_at" => "2026-12-21T08:00:00-03:00", "entries" => 5 },
                                          { "starts_at" => "2026-12-21T09:00:00-03:00", "entries" => 0 } ])
      i.reload
      expect(i).to have_attributes(status: "ok", last_error: nil)
      expect(i.last_ok_at).to be_present
      expect(i.settings["sent_through"]).to eq("2026-12-21T10:00:00-03:00")
    end

    it "nas horas comuns manda as últimas 48 h; depois de falhar, manda desde o último envio, até 7 dias, em lotes de 200" do
      i = integration!("counting_since" => "2026-12-01T00:00:00-03:00", "sent_through" => "2026-12-21T09:00:00-03:00")
      sent = stub_post
      MeuGestorTrafficJob.perform_now(i.id)
      expect(sent.first["hours"].size).to eq(48)

      i.update!(settings: i.reload.settings.merge("sent_through" => "2026-12-10T09:00:00-03:00"))
      sent.clear
      MeuGestorTrafficJob.perform_now(i.id)
      expect(sent.map { _1["hours"].size }).to eq([ 168 ])
      expect(sent.first["hours"].first["starts_at"]).to eq("2026-12-14T10:00:00-03:00")

      expect(within(tenant) { plugin.hours_to_send(i.reload, Time.zone.parse("2026-12-21 10:20")) }.size).to eq(48)
      i.update!(settings: i.reload.settings.merge("sent_through" => "2026-12-01T00:00:00-03:00"))
      stub_const("Integrations::MeuGestorTrafficPlugin::BATCH", 100)
      sent.clear
      MeuGestorTrafficJob.perform_now(i.id)
      expect(sent.map { _1["hours"].size }).to eq([ 100, 68 ])
    end

    it "falha 401, 5xx ou sem rede grava o erro, não avança e a próxima manda de novo" do
      i = integration!("counting_since" => "2026-12-21T08:00:00-03:00")
      stub_request(:post, "#{base}/api/v1/foot_traffic").to_return(status: 401, body: { error: { message: "corpo" } }.to_json)
      MeuGestorTrafficJob.perform_now(i.id)
      expect(i.reload).to have_attributes(status: "error", last_error: I18n.t("meu_gestor.errors.unauthorized"))
      expect(i.settings["sent_through"]).to be_nil

      stub_request(:post, "#{base}/api/v1/foot_traffic").to_return(status: 503, body: "")
      MeuGestorTrafficJob.perform_now(i.id)
      expect(i.reload.last_error).to eq(I18n.t("meu_gestor.errors.unavailable", status: 503))

      stub_request(:post, "#{base}/api/v1/foot_traffic").to_raise(SafeHttp::Error.new("connection refused"))
      MeuGestorTrafficJob.perform_now(i.id)
      expect(i.reload.last_error).to start_with("Sem conexão com o Meu Gestor")
      expect(i.last_error).not_to include(key)

      sent = stub_post
      MeuGestorTrafficJob.perform_now(i.id)
      expect(sent.first["hours"].map { _1["starts_at"] }).to eq(%w[2026-12-21T08:00:00-03:00 2026-12-21T09:00:00-03:00])
      expect(i.reload.status).to eq("ok")
    end

    it "local ou instalação em sombra não manda nada; sem loja ou sem ponto também não" do
      i = integration!
      within(tenant) { site.update!(shadow: true) }
      MeuGestorTrafficJob.perform_now(i.id)
      within(tenant) { site.update!(shadow: false) && tenant.update!(settings: tenant.settings.merge("shadow" => true)) }
      MeuGestorTrafficJob.perform_now(i.id)
      within(tenant) { tenant.update!(settings: tenant.settings.except("shadow")) }
      i.update!(settings: i.settings.merge("store_id" => nil))
      MeuGestorTrafficJob.perform_now(i.id)
      MeuGestorTrafficJob.perform_now(integration!("point_ids" => []).id)
      expect(a_request(:any, /gestor/)).not_to have_been_made
    end

    it "o relógio das integrações põe o envio na fila aos 3 min de cada hora, só das que têm loja" do
      i = integration!
      integration!("store_id" => nil)
      Integrations.tick(Time.zone.parse("2026-12-21 10:02"))
      expect(enqueued_jobs.count { _1["job_class"] == "MeuGestorTrafficJob" }).to eq(0)
      Integrations.tick(Time.zone.parse("2026-12-21 10:03"))
      expect(enqueued_jobs.select { _1["job_class"] == "MeuGestorTrafficJob" }.map { _1["arguments"] }).to eq([ [ i.id ] ])
    end
  end
end
