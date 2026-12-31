require "rails_helper"

# Meu Gestor · Horário da loja (minhasuite/issues#329): o /stores/:id/opening do Gestor vira o ponto "Loja aberta" (só
# leitura) e a agenda "Feriados da loja". A virada é local, pelos intervalos guardados; sem dado válido o ponto fica
# indisponível com valor nil. Endereço de exemplo e chave falsa (repo público); WebMock, sem rede.
RSpec.describe "Meu Gestor: horário da loja" do
  include ActiveJob::TestHelper

  let(:base) { "https://gestor.exemplo.com" }
  let(:key) { "svc_chave_de_teste_horario" }
  let(:store_id) { "8b0c7a52-1f7e-4b55-9a51-0c3c4cfa2a10" }
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site, name: "Loja Centro", timezone: "America/Sao_Paulo") } }
  let(:zone) { ActiveSupport::TimeZone["America/Sao_Paulo"] }

  def plugin = Integrations::MeuGestorHoursPlugin
  def params(**h) = ActionController::Parameters.new(h)
  def at(text) = zone.parse(text)

  def integration!(**settings)
    within(tenant) do
      site.integrations.create!(driver: "meu_gestor_hours", name: "Meu Gestor · Horário da loja", poll_s: 0,
                                settings: { "url" => base, "store_id" => store_id, "store_name" => "Centro",
                                            "stores" => [ { "id" => store_id, "name" => "Centro" } ] }.merge(settings),
                                credentials: { "api_key" => key }.to_json)
    end
  end

  # Seg 21/12 a sáb 26/12: 08–18 (seg–sex), 25/12 Natal fechado, 26/12 18:00 → 27/12 02:00 (passa da meia-noite),
  # 27/12 (domingo) fechado pelo dia da semana.
  def opening(configured: true, intervals: nil, closed_days: nil)
    intervals ||= [
      %w[2026-12-21T08:00:00-03:00 2026-12-21T18:00:00-03:00], %w[2026-12-22T08:00:00-03:00 2026-12-22T18:00:00-03:00],
      %w[2026-12-23T08:00:00-03:00 2026-12-23T18:00:00-03:00], %w[2026-12-24T08:00:00-03:00 2026-12-24T12:00:00-03:00],
      %w[2026-12-26T18:00:00-03:00 2026-12-27T02:00:00-03:00]
    ].map { |s, e| { starts_at: s, ends_at: e } }
    closed_days ||= [ { date: "2026-12-25", reason: "holiday", name: "Natal" }, { date: "2026-12-27", reason: "weekday", name: nil } ]
    data = { timezone: "America/Sao_Paulo", configured: configured, open_now: false }
    data.merge(configured ? { intervals: intervals, closed_days: closed_days } : { intervals: [], closed_days: [] })
  end

  def stub_opening(status: 200, data: opening)
    stub_request(:get, "#{base}/api/v1/stores/#{store_id}/opening").with(query: { from: "2026-12-21", to: "2027-01-20" }, headers: { "X-Api-Key" => key })
                                                                     .to_return(status: status, body: { data: data }.to_json)
  end

  def stub_stores(status: 200, data: [ { id: store_id, name: "Centro", city: "Fortaleza", members: 3 } ], url: base)
    stub_request(:get, "#{url}/api/v1/stores").to_return(status: status, body: { data: data }.to_json)
  end

  def open_point(i) = within(tenant) { plugin.open_point(i)&.reload }
  def calendar_point(i) = within(tenant) { plugin.device_for(i).points.find_by!(capability: "calendar") }
  def read!(i, now = Time.current) = within(tenant) { plugin.read!(i, now) }
  def tick(now) = Integrations.tick(now)

  before { allow(SafeHttp).to receive(:check!).and_return("203.0.113.7") }

  around { |ex| travel_to(Time.zone.parse("2026-12-21 10:20 -03:00")) { ex.run } }

  describe "conectar" do
    it "endereço já vem o do Meu Gestor; com uma loja só ela já vem escolhida, cria o aparelho e lê o horário; chave fora de tudo" do
      stub_stores(url: plugin::DEFAULT_URL)
      stub_request(:get, %r{\A#{plugin::DEFAULT_URL}/api/v1/stores/#{store_id}/opening}).to_return(status: 200, body: { data: opening }.to_json)
      log = StringIO.new
      logger = ActiveSupport::Logger.new(log)
      Rails.logger.broadcast_to(logger)
      o = within(tenant) { plugin.setup(site, params(url: "", api_key: key)) }
      Rails.logger.stop_broadcasting_to(logger)

      expect([ o.to, o.notice ]).to eq([ :connect, I18n.t("meu_gestor_hours.flash.connected_store") ])
      i = o.integration.reload
      expect(i.settings).to include("url" => plugin::DEFAULT_URL, "store_id" => store_id, "store_name" => "Centro")
      expect(i.settings.to_json).not_to include(key)
      expect(Integration.connection.select_value("SELECT credentials FROM integrations WHERE id = '#{i.id}'")).not_to include(key)
      expect(within(tenant) { AuditEvent.all.to_a }.to_json).not_to include(key)
      expect(log.string).not_to include(key)

      point = open_point(i)
      expect(point).to have_attributes(name: "Loja aberta", capability: "onoff", writable: false, value: true, quality: "good")
      expect(within(tenant) { point.device }).to have_attributes(driver: "virtual", integration_id: i.id, area_id: nil)
      expect(calendar_point(i).name).to eq("Feriados da loja")
      expect(plugin.roomless?).to be(true)
      expect(Integrations.plugin("meu_gestor_hours")).to eq(plugin)
    end

    it "várias lojas: escolhe depois; só vale loja da lista; trocar de loja apaga o horário da anterior" do
      stub_stores(data: [ { id: store_id, name: "Centro" }, { id: "outra", name: "Aldeota" } ])
      o = within(tenant) { plugin.setup(site, params(url: base, api_key: key)) }
      expect(o.notice).to eq(I18n.t("meu_gestor_hours.flash.connected"))
      i = o.integration
      expect(i.settings["store_id"]).to be_nil
      expect(open_point(i)).to be_nil

      o = within(tenant) { plugin.login(i, params(url: "", api_key: "", store_id: "inexistente")) }
      expect(o.alert).to eq(I18n.t("meu_gestor_hours.errors.store"))

      stub_opening
      o = within(tenant) { plugin.login(i.reload, params(url: "", api_key: "", store_id: store_id)) }
      expect(o.notice).to eq(I18n.t("meu_gestor_hours.flash.saved"))
      expect(i.reload.settings["opening"]["intervals"].size).to eq(5)
      expect(open_point(i)).to have_attributes(value: true, quality: "good")

      # Desmarcar a loja: o ponto fica indisponível na hora, sem esperar o tick.
      within(tenant) { plugin.login(i.reload, params(url: "", api_key: "", store_id: "")) }
      expect(i.reload.settings).not_to include("opening")
      expect(open_point(i)).to have_attributes(value: nil, quality: "unavailable")

      stub_request(:get, %r{/stores/outra/opening}).to_return(status: 200, body: { data: opening(configured: false) }.to_json)
      within(tenant) { plugin.login(i.reload, params(url: "", api_key: "", store_id: "outra")) }
      expect(i.reload.settings).to include("store_name" => "Aldeota")
      expect(i.settings["opening"]["configured"]).to be(false)
    end

    it "lista vazia de lojas, chave inválida (401) e chave sem o escopo (403) dão o recado, sem a chave" do
      stub_stores(data: [])
      o = within(tenant) { plugin.setup(site, params(url: base, api_key: key)) }
      expect(o.integration.settings["stores"]).to eq([])

      stub_stores(status: 401)
      o = within(tenant) { plugin.setup(site, params(url: base, api_key: key)) }
      expect([ o.to, o.alert ]).to eq([ :form, I18n.t("meu_gestor_hours.flash.test_failed", error: I18n.t("meu_gestor.errors.unauthorized")) ])

      stub_stores(status: 403)
      o = within(tenant) { plugin.setup(site, params(url: base, api_key: key)) }
      expect(o.alert).to eq(I18n.t("meu_gestor_hours.flash.test_failed", error: I18n.t("meu_gestor_hours.errors.forbidden")))
      expect(o.alert).to include("Ler a escala", "Ler a equipe")
      expect(o.alert).not_to include(key)

      expect(within(tenant) { plugin.setup(site, params(url: "http://gestor.exemplo.com", api_key: key)) }.alert).to eq(I18n.t("meu_gestor.errors.need_https"))
      expect(within(tenant) { plugin.setup(site, params(url: base, api_key: "")) }.alert).to eq(I18n.t("meu_gestor.errors.need_key"))
    end
  end

  describe "leitura e viradas" do
    it "vira no minuto de abrir e de fechar pelo guardado, sem chamar a API" do
      i = integration!
      stub_opening
      read!(i, at("2026-12-21 07:00"))
      WebMock.reset!
      tick(at("2026-12-21 07:59"))
      expect(open_point(i)).to have_attributes(value: false, quality: "good")
      tick(at("2026-12-21 08:00"))
      expect(open_point(i).value).to be(true)
      tick(at("2026-12-21 17:59"))
      expect(open_point(i).value).to be(true)
      tick(at("2026-12-21 18:00"))
      expect(open_point(i).value).to be(false)
      expect(a_request(:any, /gestor/)).not_to have_been_made
    end

    it "report! só quando o valor ou a situação mudam" do
      i = integration!
      stub_opening
      read!(i, at("2026-12-21 08:30"))
      point = open_point(i)
      expect { 3.times { |n| tick(at("2026-12-21 09:0#{n}")) } }.not_to(change { open_point(i).reported_at })
      tick(at("2026-12-21 18:00"))
      expect(open_point(i).reported_at).to eq(at("2026-12-21 18:00"))
    end

    it "intervalo que passa da meia-noite segue aberto até a hora de fechar" do
      i = integration!
      stub_opening
      read!(i)
      tick(at("2026-12-26 23:59"))
      expect(open_point(i).value).to be(true)
      tick(at("2026-12-27 01:59"))
      expect(open_point(i).value).to be(true)
      tick(at("2026-12-27 02:00"))
      expect(open_point(i).value).to be(false)
    end

    it "feriado fecha o dia e vira evento de dia inteiro na agenda; dia fechado pelo dia da semana fica fora" do
      i = integration!
      stub_opening
      read!(i)
      tick(at("2026-12-25 10:00"))
      expect(open_point(i).value).to be(false)
      events = calendar_point(i).address["events"]
      expect(events).to eq([ { "summary" => "Natal", "start" => "2026-12-25T00:00:00-03:00", "end" => "2026-12-26T00:00:00-03:00", "all_day" => true } ])
      expect(i.reload.settings["opening"]["holidays"]).to eq([ { "date" => "2026-12-25", "name" => "Natal" } ])

      within(tenant) do
        Calendars.tick(at("2026-12-25 10:00"))
        expect(Calendars.current(calendar_point(i), at("2026-12-25 10:00"))["summary"]).to eq("Natal")
        expect(Calendars.current(calendar_point(i), at("2026-12-27 10:00"))).to be_nil
      end
    end

    it "loja com open_on_holidays: o Gestor não manda o feriado e a agenda fica sem ele" do
      i = integration!
      stub_opening(data: opening(closed_days: [ { date: "2026-12-27", reason: "weekday", name: nil } ]))
      read!(i)
      expect(Calendars.events(calendar_point(i))).to eq([])
    end

    it "sem horário no Gestor (configured false): indisponível com valor nil" do
      i = integration!
      stub_opening(data: opening(configured: false))
      read!(i)
      expect(open_point(i)).to have_attributes(value: nil, quality: "unavailable")
      expect(within(tenant) { plugin.state(i.reload) }).to eq([ nil, "unavailable" ])
    end

    it "API fora: segue pelos intervalos guardados até o fim da janela lida; depois indisponível com nil; volta a good" do
      i = integration!
      stub_opening
      read!(i)
      expect(i.reload.settings["opening"]["valid_until"]).to eq("2027-01-21T00:00:00-03:00")

      stub_request(:get, %r{/opening}).to_raise(SafeHttp::Error.new("connection refused"))
      MeuGestorHoursJob.perform_now(i.id)
      expect(i.reload).to have_attributes(status: "error")
      expect(i.last_error).to start_with("Sem conexão com o Meu Gestor")
      expect(i.last_error).not_to include(key)
      tick(at("2026-12-22 09:00"))
      expect(open_point(i)).to have_attributes(value: true, quality: "good")

      travel_to(at("2027-01-21 00:00"))
      tick(Time.current)
      expect(open_point(i)).to have_attributes(value: nil, quality: "unavailable")
      tick(Time.current + 1.minute)
      expect(within(tenant) { open_point(i).events.where(kind: "quality").count }).to eq(1)
      expect(i.reload.last_error).to start_with("Sem conexão com o Meu Gestor")

      stub_request(:get, %r{/opening}).to_return(status: 200, body: { data: opening(intervals: [ { starts_at: "2027-01-20T08:00:00-03:00", ends_at: "2027-01-21T18:00:00-03:00" } ]) }.to_json)
      MeuGestorHoursJob.perform_now(i.id)
      expect(i.reload).to have_attributes(status: "ok", last_error: nil)
      expect(open_point(i)).to have_attributes(value: true, quality: "good")
    end

    it "erros do /opening: 401, 403, 5xx e dado inválido mantêm o guardado; 404 (loja apagada) derruba na hora" do
      i = integration!
      stub_opening
      read!(i)

      { 401 => I18n.t("meu_gestor.errors.unauthorized"), 403 => I18n.t("meu_gestor_hours.errors.forbidden"),
        503 => I18n.t("meu_gestor.errors.unavailable", status: 503) }.each do |status, message|
        stub_request(:get, %r{/opening}).to_return(status: status, body: { error: { message: "corpo #{key}" } }.to_json)
        MeuGestorHoursJob.perform_now(i.id)
        expect(i.reload.last_error).to eq(message)
        expect(open_point(i)).to have_attributes(value: true, quality: "good")
      end

      stub_request(:get, %r{/opening}).to_return(status: 200, body: { data: opening(intervals: [ { starts_at: "08:00", ends_at: "18:00" } ]) }.to_json)
      MeuGestorHoursJob.perform_now(i.id)
      expect(i.reload.last_error).to eq(I18n.t("meu_gestor_hours.errors.invalid"))
      expect(i.settings["opening"]["intervals"].size).to eq(5)

      stub_request(:get, %r{/opening}).to_return(status: 200, body: { data: "x" }.to_json)
      MeuGestorHoursJob.perform_now(i.id)
      expect(i.reload.last_error).to eq(I18n.t("meu_gestor_hours.errors.invalid"))

      stub_request(:get, %r{/opening}).to_return(status: 404, body: "{}")
      MeuGestorHoursJob.perform_now(i.id)
      expect(i.reload.last_error).to eq(I18n.t("meu_gestor_hours.errors.not_found"))
      expect(open_point(i)).to have_attributes(value: nil, quality: "unavailable")
    end

    it "Sincronizar relê as lojas e o horário; o relógio põe a leitura na fila aos 7 e 37 min, só das que têm loja" do
      i = integration!
      integration!("store_id" => nil)
      stub_stores
      stub_opening
      expect(within(tenant) { Integrations.sync!(i) }).to include(found: 0)
      expect(i.reload.settings["opening"]["read_at"]).to be_present

      tick(at("2026-12-21 10:06"))
      expect(enqueued_jobs.count { _1["job_class"] == "MeuGestorHoursJob" }).to eq(0)
      tick(at("2026-12-21 10:07"))
      tick(at("2026-12-21 10:37"))
      expect(enqueued_jobs.select { _1["job_class"] == "MeuGestorHoursJob" }.map { _1["arguments"] }).to eq([ [ i.id ], [ i.id ] ])

      stub_stores(status: 401)
      expect { within(tenant) { Integrations.sync!(i) } }.to raise_error(Integrations::Error)
      expect(i.reload.status).to eq("error")
    end

    it "o relógio roda cada integração no tenant dela; uma quebrada não derruba a outra" do
      i = integration!
      stub_opening
      read!(i)
      other_tenant = create(:tenant)
      other_site = within(other_tenant) { create(:site, timezone: "America/Sao_Paulo") }
      broken = within(other_tenant) do
        other_site.integrations.create!(driver: "meu_gestor_hours", name: "Outra", poll_s: 0, settings: { "opening" => { "configured" => true } })
      end
      seen = []
      allow(plugin).to receive(:apply!).and_wrap_original do |m, integration, now|
        seen << [ integration.id, ActsAsTenant.current_tenant&.id ]
        raise "quebrou" if integration.id == broken.id

        m.call(integration, now)
      end
      allow(Rails.error).to receive(:report)
      tick(at("2026-12-21 18:00"))
      expect(seen).to contain_exactly([ i.id, tenant.id ], [ broken.id, other_tenant.id ])
      expect(open_point(i).value).to be(false)
      expect(Rails.error).to have_received(:report).with(an_instance_of(RuntimeError), hash_including(handled: true))
    end
  end

  describe "automações" do
    let(:i) { integration!.tap { stub_opening && read!(_1, at("2026-12-21 07:00")) } }
    let(:camera) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "Câmera"), name: "Movimento", capability: "motion", value: false, quality: "good") } }

    def build(definition)
      within(tenant) do
        a = Automation.create!(site: site, name: "Alarme fora do horário", mode: "parallel")
        a.publish!(definition)
        a.update!(enabled: true)
        a
      end
    end

    it "movimento com \"Loja aberta está desligado\" dispara fora do horário, não dentro, nem com o ponto indisponível" do
      open = open_point(i)
      a = build({ "triggers" => [ { "type" => "state", "point" => camera.id, "to" => true } ],
                  "conditions" => [ { "type" => "state", "point" => open.id, "is" => false } ],
                  "actions" => [ { "type" => "set", "var" => "x", "value" => "alarme" } ] })
      expect(within(tenant) { Automations::Dsl.errors(a.definition, site) }).to be_empty
      motion = lambda do
        within(tenant) do
          camera.reload.report!(true)
          camera.reload.report!(false)
        end
        within(tenant) { a.runs.order(:created_at).last.status }
      end

      travel_to(at("2026-12-21 07:30"))
      tick(Time.current)
      expect(motion.call).to eq("done")
      travel_to(at("2026-12-21 10:00"))
      tick(Time.current)
      expect(motion.call).to eq("skipped")
      within(tenant) { i.update!(settings: i.settings.merge("opening" => { "configured" => false })) }
      travel_to(at("2026-12-21 20:00"))
      tick(Time.current)
      expect(open_point(i)).to have_attributes(value: nil, quality: "unavailable")
      expect(motion.call).to eq("skipped")
    end

    it "o gatilho de mudança de Loja aberta dispara na abertura e no fechamento; agenda serve de condição" do
      open = open_point(i)
      a = build({ "triggers" => [ { "type" => "state", "point" => open.id } ],
                  "conditions" => [ { "type" => "not", "conditions" => [ { "type" => "calendar", "point" => calendar_point(i).id } ] } ],
                  "actions" => [ { "type" => "set", "var" => "x", "value" => "virou" } ] })
      travel_to(at("2026-12-21 08:00"))
      tick(Time.current)
      expect(within(tenant) { a.runs.count }).to eq(1)
      travel_to(at("2026-12-21 18:00"))
      tick(Time.current)
      expect(within(tenant) { a.runs.pluck(:status) }).to eq(%w[done done])
    end

    it "ponto só leitura: comando é recusado (tela, painel, assistente e ponte passam pelo Points::Command)" do
      open = open_point(i)
      expect { within(tenant) { Points::Command.call(open, "on", source: "web", user: nil) } }
        .to raise_error(Points::Command::Error) { |e| expect(e.code).to eq(:not_writable) }
      expect(within(tenant) { Command.where(point_id: open.id).count }).to eq(0)
    end
  end
end
