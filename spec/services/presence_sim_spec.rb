require "rails_helper"

# issues#131: presença simulada (modo férias). O plano sai do histórico do
# mesmo dia da semana, uma vez por dia; o relógio só lê o plano.
RSpec.describe HelperTypes::PresenceSim do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site, timezone: "America/Sao_Paulo", latitude: -15.80, longitude: -47.90) }
  let(:dev) { create(:device, site: site, name: "Interruptores") }
  let(:sala) { light("Sala") }
  # Segunda-feira, 30/11/2026, meio-dia em Brasília (UTC-3). As semanas de antes: 23, 16, 09 e 02/11.
  let(:t0) { Time.zone.parse("2026-11-30 12:00 -03:00") }
  let(:mondays) { %w[2026-11-23 2026-11-16 2026-11-09 2026-11-02] }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def light(name, **attrs) = create(:point, device: dev, site: site, name: name, capability: "onoff", writable: true, value: false, **attrs)
  def at(date, hm) = Time.zone.parse("#{date} #{hm} -03:00")

  # Acesa de `from` a `to` (hora local) no dia.
  def lit(point, date, from, to)
    Reading.insert_all!([ { point_id: point.id, at: at(date, from), value: 1 }, { point_id: point.id, at: at(date, to), value: 0 } ], returning: false)
  end

  def sim(form = {})
    point = HelperTypes.build(site, described_class)
    ok = travel_to(t0) do
      HelperTypes.save(point, { "name" => "Férias", "lights" => [ sala.id ], "weeks" => "4", "jitter_min" => "0",
                                "after" => "18:00", "before" => "06:00" }.merge(form))
    end
    raise "não salvou: #{point.errors.full_messages}" unless ok

    point.reload
  end

  def cmd(point, command) = Points::Command.call(point, command, nil, source: "web", user: nil).tap { point.reload }
  def tick(time) = travel_to(time) { HelperTypes.tick(time) }
  def st(point) = point.reload.address["state"]

  describe "aprendizado" do
    it "padrão claro: acesa em pelo menos metade das semanas vira o intervalo do plano; outro dia da semana não conta" do
      mondays.first(3).each { |d| lit(sala, d, "19:00", "22:30") }
      lit(sala, mondays.last, "20:00", "21:00")
      lit(sala, "2026-11-24", "08:00", "09:00") # terça: fora
      p = sim
      expect(st(p)["day"]).to eq("2026-11-30")
      expect(st(p)["plan"][sala.id.to_s]).to eq([ { "on" => at("2026-11-30", "19:00").iso8601, "off" => at("2026-11-30", "22:30").iso8601 } ])
      expect(p).to have_attributes(capability: "onoff", writable: true, value: false)
      expect(described_class.summary(p)).to eq("1 luz · Manual · 18:00 → 06:00")
    end

    it "sem histórico suficiente: a luz fica de fora com o motivo" do
      lit(sala, mondays.first, "19:00", "22:00") # 1 de 4 semanas (precisa de 2)
      p = sim
      expect(st(p)["plan"]).to eq({})
      expect(st(p)["skipped"][sala.id.to_s]).to eq("reason" => "no_history", "have" => 1, "need" => 2)
      expect(described_class.reason_text(st(p)["skipped"][sala.id.to_s])).to eq("Sem histórico suficiente: dado em 1 de 2 semanas.")
    end

    it "fuso do local (não UTC): 22:00–23:30 em Brasília é terça em UTC e conta na segunda local" do
      mondays.each { |d| lit(sala, d, "22:00", "23:30") }
      expect(at(mondays.first, "22:00").utc.wday).to eq(2)
      p = sim
      expect(st(p)["plan"][sala.id.to_s]).to eq([ { "on" => at("2026-11-30", "22:00").iso8601, "off" => at("2026-11-30", "23:30").iso8601 } ])
    end

    it "só dentro da janela: uso de dia não entra (não costuma acender na janela)" do
      mondays.each { |d| lit(sala, d, "12:00", "14:00") }
      p = sim
      expect(st(p)["skipped"][sala.id.to_s]).to eq("reason" => "never_on")
      tick(at("2026-11-30", "13:00"))
      expect(sala.commands.count).to eq(0)
    end

    it "janela do pôr ao nascer do sol (padrão) corta o fim da tarde" do
      mondays.each { |d| lit(sala, d, "17:00", "21:00") }
      p = sim("after" => "", "before" => "")
      expect(p.address.values_at("after", "before")).to eq(%w[sunset sunrise])
      item = st(p)["plan"][sala.id.to_s].first
      on = Time.zone.parse(item["on"])
      expect(on).to be > at("2026-11-30", "18:00") # o pôr do sol em Brasília no fim de novembro passa das 18h
      expect(item["off"]).to eq(at("2026-11-30", "21:00").iso8601)
    end

    it "variação sorteada uma vez por intervalo e dentro da janela" do
      mondays.each { |d| lit(sala, d, "19:00", "22:00") }
      p = sim("jitter_min" => "15")
      travel_to(t0) { cmd(p, "on") }
      item = st(p)["plan"][sala.id.to_s].first
      expect(Time.zone.parse(item["on"])).to be_between(at("2026-11-30", "18:45"), at("2026-11-30", "19:15"))
      expect(Time.zone.parse(item["off"])).to be_between(at("2026-11-30", "21:45"), at("2026-11-30", "22:15"))
      tick(at("2026-11-30", "12:01"))
      tick(at("2026-11-30", "12:02"))
      expect(st(p)["plan"][sala.id.to_s].first.slice("on", "off")).to eq(item.slice("on", "off"))
    end

    it "o relógio não lê o histórico (só o plano guardado)" do
      mondays.each { |d| lit(sala, d, "19:00", "22:00") }
      p = sim
      travel_to(t0) { cmd(p, "on") }
      sql = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, e| sql << e[:sql] if e[:sql] =~ /SELECT.*FROM "readings/m }
      tick(at("2026-11-30", "18:30"))
      tick(at("2026-11-30", "19:00"))
      ActiveSupport::Notifications.unsubscribe(sub)
      expect(sala.reload.value).to be(true)
      expect(sql).to eq([])
      expect(p.reload.value).to be(true)
    end
  end

  describe "relógio" do
    let(:quarto) { light("Quarto") }
    let(:cozinha) { light("Cozinha") }

    before do
      mondays.each do |d|
        lit(sala, d, "19:00", "22:30")
        lit(quarto, d, "20:00", "21:00")
        lit(cozinha, d, "19:00", "20:00")
      end
    end

    it "acende no começo, apaga no fim, nada fora da janela, não apaga luz que não acendeu e sobrevive a reinício" do
      p = sim("lights" => [ sala.id, quarto.id, cozinha.id ])
      travel_to(at("2026-11-30", "17:00")) { cmd(p, "on") }
      expect(sala.commands.count).to eq(0)

      cozinha.report!(true) # alguém acendeu antes da hora
      tick(at("2026-11-30", "19:00"))
      expect([ sala.reload.value, cozinha.reload.value ]).to eq([ true, true ])
      expect(cozinha.commands.count).to eq(0)
      expect(st(p)["lit"]).to eq([ sala.id.to_s ])
      c = sala.commands.last
      expect(c).to have_attributes(command: "on", source: "automation", origin_point_id: p.id, origin_kind: "helper", origin_id: p.id)
      travel_to(at("2026-11-30", "19:01")) { expect(described_class.value_text(p.reload)).to eq("Ativo · Quarto acende às 20:00") }

      # Reinício: outra instância do ponto, estado só no banco.
      fresh = Point.find(p.id)
      tick(at("2026-11-30", "20:00"))
      tick(at("2026-11-30", "20:00"))
      expect(quarto.reload.value).to be(true)
      expect(quarto.commands.count).to eq(1)
      expect(fresh.reload.address.dig("state", "lit")).to contain_exactly(sala.id.to_s, quarto.id.to_s)

      tick(at("2026-11-30", "21:00"))
      expect(quarto.reload.value).to be(false)
      tick(at("2026-11-30", "22:30"))
      expect([ sala.reload.value, cozinha.reload.value ]).to eq([ false, true ]) # a cozinha não é dele: fica acesa
      expect(cozinha.commands.count).to eq(0)
      expect(st(p)["lit"]).to eq([])

      log = described_class.log(p.reload)
      expect(log.first).to include("action" => "off", "name" => "Sala", "status" => "sent")
      expect(log.map { |e| e["action"] }).to eq(%w[off off on on start])
    end

    it "desligar o modo apaga só o que ele acendeu" do
      p = sim("lights" => [ sala.id, cozinha.id ])
      travel_to(at("2026-11-30", "18:00")) { cmd(p, "on") }
      cozinha.report!(true)
      tick(at("2026-11-30", "19:05"))
      travel_to(at("2026-11-30", "19:10")) { cmd(p, "off") }
      expect([ sala.reload.value, cozinha.reload.value, p.value ]).to eq([ false, true, false ])
    end

    it "desligar o modo com várias luzes acesas por ele apaga todas" do
      p = sim("lights" => [ sala.id, quarto.id, cozinha.id ])
      travel_to(at("2026-11-30", "18:00")) { cmd(p, "on") }
      tick(at("2026-11-30", "19:00"))
      tick(at("2026-11-30", "20:00"))
      expect(st(p)["lit"]).to contain_exactly(sala.id.to_s, quarto.id.to_s) # a cozinha apagou às 20:00
      travel_to(at("2026-11-30", "20:10")) { cmd(p, "off") }
      expect([ sala.reload.value, quarto.reload.value, cozinha.reload.value ]).to eq([ false, false, false ])
      expect(st(p)["lit"]).to eq([])
    end

    it "erro num ponto não para os outros" do
      p = sim("lights" => [ cozinha.id, sala.id ])
      travel_to(at("2026-11-30", "18:00")) { cmd(p, "on") }
      cozinha.update!(disabled: true)
      tick(at("2026-11-30", "19:00"))
      expect(sala.reload.value).to be(true)
      fail_entry = described_class.log(p.reload).find { |e| e["name"] == "Cozinha" }
      expect(fail_entry).to include("status" => "failed", "detail" => "Ponto desativado.")
    end

    it "vira o dia: plano novo na meia-noite local; o que segue aceso continua e apaga no fim" do
      mondays.each do |d|
        Reading.insert_all!([ { point_id: sala.id, at: at(d, "23:00"), value: 1 }, { point_id: sala.id, at: at(d, "23:00") + 90.minutes, value: 0 } ], returning: false)
      end
      %w[2026-11-24 2026-11-17 2026-11-10 2026-11-03].each { |d| lit(quarto, d, "05:00", "05:30") }
      p = sim("lights" => [ sala.id, quarto.id ])
      travel_to(at("2026-11-30", "22:45")) { cmd(p, "on") }
      expect(st(p)["plan"][sala.id.to_s].last).to eq("on" => at("2026-11-30", "23:00").iso8601, "off" => nil)
      tick(at("2026-11-30", "23:00"))
      expect(sala.reload.value).to be(true)
      tick(at("2026-12-01", "00:00"))
      expect(st(p)["day"]).to eq("2026-12-01")
      expect(st(p)["plan"].keys).to contain_exactly(sala.id.to_s, quarto.id.to_s)
      expect([ sala.reload.value, sala.commands.count ]).to eq([ true, 1 ])
      tick(at("2026-12-01", "00:30"))
      expect([ sala.reload.value, sala.commands.count ]).to eq([ false, 2 ])
      tick(at("2026-12-01", "05:00"))
      expect(quarto.reload.value).to be(true)
    end
  end

  describe "ponto crítico" do
    it "o cadastro recusa e a execução pula o que virou crítico depois" do
      sirene = light("Sirene", risk: "critical")
      point = HelperTypes.build(site, described_class)
      expect(HelperTypes.save(point, { "name" => "F", "lights" => [ sirene.id ], "after" => "18:00", "before" => "06:00" })).to be(false)
      expect(point.errors.full_messages).to include("Ponto crítico não entra na presença simulada: Sirene.")
      expect(HelperTypes.save(point, { "name" => "F", "lights" => [ "" ] })).to be(false)
      expect(point.errors.full_messages).to include("Escolha ao menos uma luz.")

      quarto = light("Quarto")
      mondays.each { |d| lit(sala, d, "19:00", "22:00"); lit(quarto, d, "19:00", "22:00") }
      p = sim("lights" => [ sala.id, quarto.id ])
      travel_to(at("2026-11-30", "18:00")) { cmd(p, "on") }
      quarto.update!(risk: "critical") # virou crítico depois do cadastro: não acende
      tick(at("2026-11-30", "19:00"))
      expect([ sala.reload.value, quarto.reload.value, quarto.commands.count ]).to eq([ true, false, 0 ])
      sala.update!(risk: "critical") # acesa por ele e virou crítica: não apaga
      tick(at("2026-11-30", "22:00"))
      expect([ sala.reload.value, sala.commands.count ]).to eq([ true, 1 ])
    end
  end

  describe "automático pela presença" do
    let(:net) { create(:point, site: site, device: create(:device, site: site, name: "Roteador"), name: "Conectado", capability: "onoff", device_class: "presence", value: true, writable: false) }
    let!(:ana) do
      pt = HelperTypes.build(site, HelperTypes::Person)
      HelperTypes.save(pt, { "name" => "Ana", "sources" => [ net.id ], "away_delay_min" => "0" }) or raise pt.errors.full_messages.inspect
      pt
    end
    let(:home) { HelperTypes::Zone.home(site) }

    before { mondays.each { |d| lit(sala, d, "19:00", "22:00") } }

    def leave! = home.report!(0)
    def back! = home.report!(1)

    it "liga quando a casa fica vazia, desliga e apaga o que acendeu quando alguém volta" do
      expect(home.value).to eq(1)
      p = sim("activation" => "auto")
      expect(p.address["sources"]).to eq([ home.id ])
      travel_to(at("2026-11-30", "19:30")) do
        leave!
        expect(p.reload.value).to be(true)
        expect(sala.reload.value).to be(true)
        expect(described_class.log(p).last).to include("action" => "start", "detail" => "A casa ficou vazia.")
      end
      travel_to(at("2026-11-30", "20:00")) do
        back!
        expect([ p.reload.value, sala.reload.value ]).to eq([ false, false ])
        expect(described_class.log(p).find { |e| e["action"] == "stop" }).to include("detail" => "Alguém voltou.")
      end
    end

    it "desligado à mão com a casa vazia fica desligado até a próxima saída" do
      p = sim("activation" => "auto")
      travel_to(at("2026-11-30", "18:00")) { leave! }
      expect(p.reload.value).to be(true)
      travel_to(at("2026-11-30", "18:10")) { cmd(p, "off") }
      tick(at("2026-11-30", "18:11"))
      tick(at("2026-11-30", "19:00"))
      expect([ p.reload.value, sala.reload.value ]).to eq([ false, false ])
      travel_to(at("2026-11-30", "19:10")) { back! }
      expect(p.reload.value).to be(false)
      travel_to(at("2026-11-30", "19:20")) { leave! }
      expect([ p.reload.value, sala.reload.value ]).to eq([ true, true ])
    end

    it "sem pessoa cadastrada no local, o automático é recusado" do
      ana.destroy!
      point = HelperTypes.build(site, described_class)
      ok = HelperTypes.save(point, { "name" => "F", "lights" => [ sala.id ], "activation" => "auto", "after" => "18:00", "before" => "06:00" })
      expect(ok).to be(false)
      expect(point.errors.full_messages).to include("O modo automático precisa de ao menos uma pessoa cadastrada no local.")
    end
  end

  describe "sombra" do
    it "com o local em sombra nada sai: o Shadow registra e a lista mostra o teria feito" do
      mondays.each { |d| lit(sala, d, "19:00", "22:00") }
      p = sim
      site.update!(shadow: true)
      travel_to(at("2026-11-30", "18:00")) { cmd(p, "on") }
      expect(p.value).to be(true)
      expect { tick(at("2026-11-30", "19:00")) }.to change(ShadowAction, :count).by(1)
      expect(sala.reload.value).to be(false)
      expect(sala.commands.count).to eq(0)
      expect(described_class.log(p.reload).first).to include("action" => "on", "status" => "shadow")
      expect { tick(at("2026-11-30", "22:00")) }.to change(ShadowAction, :count).by(1)
      expect(described_class.log(p.reload).first).to include("action" => "off", "status" => "shadow")
    end
  end
end
