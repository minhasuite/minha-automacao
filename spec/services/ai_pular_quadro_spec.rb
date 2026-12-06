require "rails_helper"

# "Pedir à IA" com "Pular se o quadro for quase igual ao último enviado" (issues#134): o quadro repetido não chama
# o provedor, não conta no limite, aparece no trace e vira um AiCall "skipped"; o quadro com alguém pequeno chama.
RSpec.describe "Pedir à IA: pular quadro igual" do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:go2rtc) { within(tenant) { create(:device, site: site, driver: "go2rtc", name: "DVR") } }
  let!(:calcada) { within(tenant) { create(:point, device: go2rtc, site: site, key: "calcada.cam", capability: "stream", name: "Calçada") } }
  let!(:garagem) { within(tenant) { create(:point, device: go2rtc, site: site, key: "garagem.cam", capability: "stream", name: "Garagem") } }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  # Quadro do substream (640×360): degradê com textura; `pessoa` desenha um retângulo claro de ~3% da área.
  def frame(pessoa: false, q: 85, w: 640, h: 360)
    xyz = Vips::Image.xyz(w, h)
    img = ((xyz[0] * 0.15) + (xyz[1] * 0.25) + ((xyz[0] * 7) % 23) + 20).cast(:uchar)
    img = img.draw_rect(250, w / 2, h / 2, (w * 0.17).round, (h * 0.17).round, fill: true) if pessoa
    img.colourspace(:srgb).jpegsave_buffer(Q: q)
  end

  def fake_provider!
    seen = []
    klass = Class.new(Ai::Providers::Base) do
      describe key: "eco", label: "Eco de teste", default_model: "eco-1", capabilities: %i[text image structured], key_required: false
      define_method(:complete) do |model:, user:, **|
        seen << model
        Ai::Providers::Base::Result.new(data: "viu #{user.count { |b| b[:type] == 'image' }}", usage: { input: 10, output: 5 })
      end
    end
    stub_const("Ai::Providers::Eco", klass)
    stub_const("Ai::PROVIDERS", Ai::PROVIDERS + %w[Eco])
    AiAccount.create!(provider: "eco")
    seen
  end

  def automation(action)
    a = Automation.create!(site: site, name: "Calçada #{SecureRandom.hex(3)}", kind: "automation", mode: "single")
    a.publish!({ "triggers" => [ { "type" => "manual" } ],
                 "actions" => [ { "type" => "ai_task", "prompt" => "Tem alguém?", "response_variable" => "ia" }.merge(action),
                                { "type" => "if", "conditions" => [ { "type" => "expr", "expr" => "ia.skipped" } ],
                                  "then" => [ { "type" => "set", "var" => "x", "value" => "pulou" } ],
                                  "else" => [ { "type" => "set", "var" => "x", "value" => "chamou" } ] } ] })
    a.update!(enabled: true)
    a
  end

  def fire(a) = a.fire!({ "type" => "manual" })
  def step(run) = run.steps.find { |s| s["title"] == "Pedir à IA" }

  it "quadro igual pula (sem provedor, fora do limite, no trace); quadro com alguém pequeno chama" do
    seen = fake_provider!
    tenant.update!(settings: { "ai" => { "limit_calls" => 5 } })
    a = automation("cameras" => [ "calcada.cam" ], "skip_same" => true)
    vazio = frame
    allow(Cameras::Still).to receive(:fetch).and_return(vazio, frame(q: 80), frame(pessoa: true))

    first = fire(a) # sem referência: chama e guarda
    expect(first.state["vars"]).to include("x" => "chamou", "ia" => include("skipped" => false, "data" => "viu 1"))
    expect(seen.size).to eq(1)

    again = fire(a.reload) # mesma cena, reencodada: pula
    expect(again.status).to eq("done")
    expect(seen.size).to eq(1)
    expect(again.state["vars"]["x"]).to eq("pulou")
    expect(again.state["vars"]["ia"]).to include("skipped" => true, "data" => nil, "tokens" => 0, "cost" => 0)
    expect(step(again)).to include("result" => "ok")
    expect(step(again)["detail"]).to match(/\Apulada: quadro igual \(\d+,\d%\)\z/)
    skipped = AiCall.find_by(status: "skipped")
    expect(skipped).to have_attributes(source: "automacao", site_id: site.id, automation_id: a.id, provider: "eco", cost: 0, input_tokens: 0, output_tokens: 0)
    expect(skipped.status_label).to eq("Pulada (quadro igual)")
    budget = Ai::Budget.for(tenant.reload)
    expect([ budget.calls, budget.skipped ]).to eq([ 1, 1 ])
    expect(budget.cost).to eq(AiCall.find_by(status: "ok").cost.to_f)
    expect(AiCall.charged.count).to eq(1)

    person = fire(a.reload) # alguém pequeno (~3% da área) na calçada: chama
    expect(person.state["vars"]["x"]).to eq("chamou")
    expect(seen.size).to eq(2)
    expect(Ai::Budget.for(tenant).calls).to eq(2)
  end

  it "desligado por padrão, sem câmera ou com câmera sem quadro: chama sempre" do
    seen = fake_provider!
    allow(Cameras::Still).to receive(:fetch).and_return(frame)
    off = automation("cameras" => [ "calcada.cam" ])
    2.times { fire(off.reload) }
    expect(seen.size).to eq(2)

    sem_camera = automation("skip_same" => true)
    2.times { fire(sem_camera.reload) }
    expect(seen.size).to eq(4)

    duas = automation("cameras" => [ "calcada.cam", "garagem.cam" ], "skip_same" => true)
    fire(duas)
    allow(Cameras::Still).to receive(:fetch).with(calcada).and_return(frame)
    allow(Cameras::Still).to receive(:fetch).with(garagem).and_raise(Drivers::Go2rtc::Error, "sem sinal")
    run = fire(duas.reload)
    expect(run.state["vars"]["x"]).to eq("chamou") # uma câmera sem quadro = não pula
    expect(seen.size).to eq(6)
    expect(AiCall.where(status: "skipped")).to be_empty
  end

  it "pula só se todas as câmeras ficarem abaixo do limiar; a referência é por automação" do
    seen = fake_provider!
    duas = automation("cameras" => [ "calcada.cam", "garagem.cam" ], "skip_same" => true, "skip_threshold" => 1.5)
    outra = automation("cameras" => [ "calcada.cam" ], "skip_same" => true)
    allow(Cameras::Still).to receive(:fetch).and_return(frame)
    fire(duas)
    fire(outra) # a primeira não faz a outra pular
    expect(seen.size).to eq(2)

    allow(Cameras::Still).to receive(:fetch).with(calcada).and_return(frame)
    allow(Cameras::Still).to receive(:fetch).with(garagem).and_return(frame(pessoa: true))
    expect(fire(duas.reload).state["vars"]["x"]).to eq("chamou")
    allow(Cameras::Still).to receive(:fetch).and_return(frame) # garagem voltou, mas a referência é o último enviado (com a pessoa)
    expect(fire(duas.reload).state["vars"]["x"]).to eq("chamou")
    expect(fire(duas.reload).state["vars"]["x"]).to eq("pulou")
    expect(seen.size).to eq(4)
  end

  it "simulação não chama nem compara; o limiar é validado de 0,1 a 50" do
    seen = fake_provider!
    expect(Cameras::Still).not_to receive(:fetch)
    sim = automation("cameras" => [ "calcada.cam" ], "skip_same" => true).simulate!
    expect(sim.steps.pluck("result")).to include("simulated")
    expect(seen).to be_empty

    bad = { "triggers" => [ { "type" => "manual" } ],
            "actions" => [ { "type" => "ai_task", "prompt" => "x", "skip_same" => true, "skip_threshold" => 0 },
                           { "type" => "ai_task", "prompt" => "x", "skip_threshold" => 51 },
                           { "type" => "ai_task", "prompt" => "x", "skip_same" => true, "skip_threshold" => 0.5 } ] }
    errors = Automations::Dsl.errors(bad, site)
    expect(errors.count { |m| m.include?("limiar do pulo de 0,1 a 50") }).to eq(2)
  end

  describe Ai::FrameDiff do
    it "conta a fração de pixels mudados, não a média: ~3% da área aparece acima de 1%" do
      a = described_class.thumb(frame)
      expect(a.bytesize).to eq(64 * 36)
      expect(described_class.changed(a, described_class.thumb(frame(q: 70))) * 100).to be < 1
      pct = described_class.changed(a, described_class.thumb(frame(pessoa: true))) * 100
      warn format("[bench] pessoa de %.1f%% da área → %.2f%% dos pixels mudados", 0.17 * 0.17 * 100, pct) if ENV["BENCH"]
      expect(pct).to be_between(1.5, 6)
      expect(described_class.changed(a, nil)).to eq(1.0)
    end

    it "custa milissegundos num quadro do substream" do
      jpeg = frame(pessoa: true)
      ref = described_class.thumb(frame)
      described_class.changed(described_class.thumb(jpeg), ref) # aquece o libvips
      n = 20
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      n.times { described_class.changed(described_class.thumb(jpeg), ref) }
      ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000 / n
      warn format("[bench] Ai::FrameDiff 640x360: %.2f ms por comparação (miniatura + diferença)", ms) if ENV["BENCH"]
      expect(ms).to be < 100
    end
  end
end
