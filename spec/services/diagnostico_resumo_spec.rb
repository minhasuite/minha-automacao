require "rails_helper"

# Diagnóstico com IA no resumo diário (issues#137): fatos agregados de 7 dias → uma chamada por local (origem
# "resumo", saída estruturada) → `digest_diagnoses`; o resumo só lê o guardado. Provedor falso, nunca o de verdade.
RSpec.describe "Diagnóstico com IA no resumo diário" do
  let(:tenant) { create(:tenant) }
  let!(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let(:dvr) { within(tenant) { create(:device, site: site, name: "DVR 192.168.1.10", address: { "host" => "192.168.1.10" }) } }
  let!(:canal) { within(tenant) { create(:point, device: dvr, site: site, name: "Canal 19 aa:bb:cc:dd:ee:ff") } }
  let(:outro) { within(tenant) { create(:site, name: "Loja") } }
  let!(:alheio) { within(tenant) { create(:point, device: create(:device, site: outro, name: "Portão da loja"), site: outro) } }
  let(:now) { Time.zone.parse("2026-12-06 08:10:00 UTC") } # 05:10 em São Paulo
  let(:calls) { [] }
  let(:answer) { { "readings" => [ reading(canal.id) ] } }

  around { |ex| ActsAsTenant.with_tenant(tenant) { travel_to(now) { ex.run } } }

  before { allow(ServerVitals).to receive(:state).and_return({}) }

  def reading(id, type: "point", text: "Canal 19 do DVR caiu 6 vezes entre 06h-08h: provável sol ou fonte")
    { "text" => text, "subject_type" => type, "subject_id" => id, "confidence" => "média" }
  end

  def fake_provider!(capabilities: %i[text structured], &reply)
    seen = calls
    resp = answer
    klass = Class.new(Ai::Providers::Base) do
      describe key: "eco", label: "Eco de teste", default_model: "eco-1", capabilities: capabilities, key_required: false
      define_method(:complete) do |**args|
        seen << args
        data = reply ? reply.call : resp
        Ai::Providers::Base::Result.new(data: data, usage: { input: 100, output: 20 })
      end
    end
    stub_const("Ai::Providers::Eco", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[Eco])
    AiAccount.create!(provider: "eco")
  end

  def enable! = tenant.update!(settings: tenant.settings.to_h.merge("ai" => { "diagnosis_enabled" => true }))

  # Quedas e voltas do canal em dias seguidos, sempre às 06:30 de São Paulo (faixa 06h-08h).
  def quedas!(days: 3)
    days.times do |i|
      at = now.in_time_zone("America/Sao_Paulo").beginning_of_day - (i + 1).days + 6.hours + 30.minutes
      Event.create!(site: site, point: canal, kind: "quality", payload: { "from" => "good", "to" => "unavailable" }, at: at)
      Event.create!(site: site, point: canal, kind: "quality", payload: { "from" => "unavailable", "to" => "good" }, at: at + 20.minutes)
    end
  end

  def run! = Notifications::DailyDiagnosis.run(tenant, now: now)
  def sent_facts = JSON.parse(calls.first[:user].to_s.lines.drop(1).join) # Casa vem antes da Loja
  def digest = Notifications::Digest.build(owner, now)
  def diagnosis_part = digest.find { |p| p["key"] == "diagnosis" }

  it "repetição por horário vira leitura guardada com data e local, na origem resumo, e aparece no resumo por último" do
    fake_provider!
    enable!
    quedas!
    run!

    row = DigestDiagnosis.sole
    expect(row).to have_attributes(site_id: site.id, date: Date.new(2026, 12, 6), locale: "pt-BR")
    expect(row.readings.sole).to include("subject_type" => "point", "subject_id" => canal.id, "confidence" => "média")
    expect(AiCall.sole).to have_attributes(source: "resumo", site_id: site.id, status: "ok")
    expect(calls.sole[:schema]).to be_present
    expect(calls.sole[:timeout]).to eq(Ai::Request::TIMEOUT[:background])
    expect(calls.sole[:system]).to include("provável", "português do Brasil")

    subject = sent_facts["subjects"].find { |s| s["type"] == "point" }
    expect(subject).to include("type" => "point", "id" => canal.id, "drops_7d" => 3, "returns_7d" => 3, "drops_24h" => 1,
                               "drops_by_band_7d" => { "06h-08h" => 3 })
    expect(sent_facts["period_days"]).to eq(7)

    expect(diagnosis_part).to include("label" => "Diagnóstico", "lines" => [ "Casa: #{row.readings.sole["text"]}" ]) # vê dois locais
    expect(digest.last["key"]).to eq("diagnosis")
    expect(AiCall.count).to eq(1) # o resumo não chamou a IA
  end

  it "regrava o dia (idempotente), aceita a de ontem e esconde a mais velha; a limpeza leva o que passou de 30 dias" do
    fake_provider!
    enable!
    quedas!
    2.times { run! }
    expect(DigestDiagnosis.count).to eq(1)

    DigestDiagnosis.sole.update!(date: Date.new(2026, 12, 5))
    expect(diagnosis_part).to be_present
    DigestDiagnosis.sole.update!(date: Date.new(2026, 12, 4))
    expect(diagnosis_part).to be_nil

    DigestDiagnosis.sole.update!(date: Date.new(2026, 11, 1))
    allow(Notifications::DailyDiagnosis::Facts).to receive(:new).and_wrap_original { |m, *a, **k| m.call(*a, **k).tap { |f| allow(f).to receive(:empty?).and_return(true) } }
    run!
    expect(DigestDiagnosis.count).to eq(0)
  end

  it "dia sem fato não chama o provedor e não grava" do
    fake_provider!
    enable!
    run!
    expect(calls).to be_empty
    expect(AiCall.count).to eq(0)
    expect(DigestDiagnosis.count).to eq(0)
    expect(diagnosis_part).to be_nil
  end

  it "erro do provedor ou JSON fora do formato: nada gravado, erro reportado e o resumo sai normal" do
    fake_provider! { raise Ai::Client::Error, "fora do ar" }
    enable!
    quedas!
    Command.create!(site: site, point: canal, command: "turn_on", status: "failed", source: "automation")
    expect(Rails.error).to receive(:report).with(an_instance_of(Ai::Client::Error), hash_including(handled: true))
    run!
    expect(DigestDiagnosis.count).to eq(0)
    expect(digest.map { |p| p["key"] }).to include("failures")
    expect(diagnosis_part).to be_nil
  end

  it "resposta sem a lista é fora do formato" do
    fake_provider! { "não sei" }
    enable!
    quedas!
    expect(Rails.error).to receive(:report).with(an_instance_of(Notifications::DailyDiagnosis::BadAnswer), hash_including(handled: true))
    run!
    expect(DigestDiagnosis.count).to eq(0)
  end

  it "texto com JSON é lido; lista que não é lista é fora do formato" do
    fake_provider! { "Aqui: #{answer.to_json}" }
    enable!
    quedas!
    run!
    expect(DigestDiagnosis.count).to eq(1)
    expect { Notifications::DailyDiagnosis.accept(Notifications::DailyDiagnosis::Facts.new(site), { "readings" => "x" }) }
      .to raise_error(Notifications::DailyDiagnosis::BadAnswer)
  end

  it "sem AiAccount ou com diagnosis_enabled falso: nada é chamado e a parte não aparece" do
    enable!
    quedas!
    run!
    expect(AiCall.count).to eq(0)

    fake_provider!
    tenant.update!(settings: { "ai" => { "diagnosis_enabled" => false } })
    expect(Notifications::DailyDiagnosis::Facts).not_to receive(:new)
    run!
    expect(calls).to be_empty
    DigestDiagnosis.create!(site: site, date: Date.new(2026, 12, 6), readings: [ reading(canal.id) ])
    expect(diagnosis_part).to be_nil
  end

  it "descarta a leitura que cita ponto de outro local, server sem fato, texto vazio ou longo; fica a válida" do
    answer["readings"] = [ reading(alheio.id), reading("server", type: "server"), reading(canal.id, text: " "),
                           reading(canal.id, text: "x" * 201), reading(dvr.id, type: "device", text: "DVR instável antes de sumir: pode ser a fonte") ]
    fake_provider!
    enable!
    quedas!
    run!
    expect(DigestDiagnosis.sole.readings.map { |r| r["subject_id"] }).to eq([ dvr.id ])

    answer["readings"] = [ reading(alheio.id) ]
    DigestDiagnosis.delete_all
    run!
    expect(DigestDiagnosis.count).to eq(0) # todas descartadas = nada guardado
  end

  it "os fatos enviados não levam IP, MAC nem URL (achado IpChanged), e o servidor entra com a última queda" do
    allow(Diagnostics::Fixes::ApplyIp).to receive(:candidate).and_return([ "10.0.0.99", "udp" ])
    allow(ServerVitals).to receive(:state).and_return({ "temp" => 70, "last_outage" => { "from" => (now - 2.days).iso8601, "to" => (now - 2.days + 1.hour).iso8601, "seconds" => 3600 } })
    answer["readings"] << reading("server", type: "server", text: "Servidor ficou sem internet por 1 h: pode ser o roteador")
    fake_provider!
    enable!
    quedas!
    run!

    raw = calls.map { |c| c[:user].to_s }.join("\n")
    expect(raw).not_to match(Sensitive::PATTERNS[0])
    expect(raw).not_to match(Sensitive::PATTERNS[1])
    expect(raw).not_to match(Sensitive::PATTERNS[2])
    expect(raw).not_to include("rtsp", "@exemplo.com", "\"host\"")
    device = sent_facts["subjects"].find { |s| s["type"] == "device" }
    expect(device["findings"]).to include(include("rule" => "ip_changed"))
    expect(sent_facts["server"]).to include("temperature_c" => 70, "last_outage" => include("kind" => "network", "minutes" => 60))
    expect(DigestDiagnosis.find_by(site: site).readings.map { |r| r["subject_type"] }).to eq(%w[point server])
  end

  it "local em sombra não chama a IA" do
    fake_provider!
    enable!
    quedas!
    site.update!(shadow: true)
    run!
    expect(calls).to be_empty
    expect(DigestDiagnosis.count).to eq(0)
  end

  it "limite estourado ou provedor sem saída estruturada: nada gravado" do
    fake_provider!(capabilities: %i[text])
    enable!
    quedas!
    allow(Rails.error).to receive(:report)
    run!
    expect(calls).to be_empty
    expect(DigestDiagnosis.count).to eq(0)

    tenant.update!(settings: { "ai" => { "diagnosis_enabled" => true, "limit_calls" => 1 } })
    run!
    expect(AiCall.where(status: "blocked")).to exist
    expect(DigestDiagnosis.count).to eq(0)
  end

  it "escreve no idioma do dono mais antigo e marca o local quando a pessoa vê mais de um" do
    owner.update!(dashboard_prefs: { "locale" => "es" })
    fake_provider!
    enable!
    quedas!
    run!
    expect(DigestDiagnosis.sole.locale).to eq("es")
    expect(calls.sole[:system]).to include("espanhol")
    expect(diagnosis_part["lines"].sole).to start_with("Casa: ")
  end

  it "o job percorre as instalações e um erro num local não para os outros" do
    fake_provider!
    enable!
    quedas!
    allow(Notifications::DailyDiagnosis).to receive(:generate!).and_call_original
    allow(Notifications::DailyDiagnosis).to receive(:generate!).with(have_attributes(name: "Casa"), now: anything).and_raise("quebrou")
    allow(Rails.error).to receive(:report)
    Notifications::DailyDiagnosis.run_all(now: now)
    expect(Rails.error).to have_received(:report).with(an_instance_of(RuntimeError), hash_including(handled: true)).once
    expect(Notifications::DailyDiagnosis).to have_received(:generate!).with(have_attributes(name: "Loja"), now: anything)
    expect { DigestDiagnosisJob.perform_now }.not_to raise_error
  end

  it "entra no zerar e no exportar; o AiCall aceita a origem resumo" do
    DigestDiagnosis.create!(site: site, date: Date.new(2026, 12, 6), readings: [ reading(canal.id) ])
    expect(Accounts::WipeData::MODELS.index(DigestDiagnosis)).to be < Accounts::WipeData::MODELS.index(Site)
    expect(Accounts::ExportData.call(tenant, owner)[:digest_diagnoses].size).to eq(1)
    expect(AiCall::SOURCES).to include("resumo")
    expect(Ai::Request::BACKGROUND).to include("resumo")
  end

  it "Ai::Budget.save! liga o diagnóstico sem apagar os limites, e os limites sem apagar o diagnóstico" do
    Ai::Budget.save!(tenant, { limit_calls: "5" })
    Ai::Budget.save!(tenant, { diagnosis_enabled: "1" })
    expect(Ai::Budget.for(tenant.reload)).to have_attributes(limit_calls: 5, diagnosis_enabled?: true)
    Ai::Budget.save!(tenant, { limit_usd: "2" })
    expect(Ai::Budget.for(tenant.reload)).to have_attributes(limit_calls: nil, limit_usd: 2.0, diagnosis_enabled?: true)
    Ai::Budget.save!(tenant, { diagnosis_enabled: "0" })
    expect(Ai::Budget.for(tenant.reload)).to have_attributes(limit_usd: 2.0, diagnosis_enabled?: false)
  end
end
