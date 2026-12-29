require "rails_helper"

# Assistente de aprender o ar IR botão a botão (issues#415): os códigos do
# controle vão para o endereço do aparelho de ar (formato do SmartIR, como a
# biblioteca), Desligar primeiro, e o ar sai igual ao da parte 1 só com o que
# tem código. Aprende pelo caminho de sempre (Points::Command → job → learn do
# transporte) contra o FakeTuyaDevice e o FakeBroadlink; nenhum ar de verdade.
RSpec.describe IrClimate::Learn do
  let(:tenant) { create(:tenant) }
  let(:site) { create(:site) }
  let(:fake) { FakeTuyaDevice.new(version: "3.3", state: { "201" => "", "1" => false }) }
  let(:hub) do
    create(:device, site: site, name: "SKH | Controle Remoto", driver: "tuya_local", external_id: "hub1", credential: FakeTuyaDevice::KEY,
                    address: { "host" => "127.0.0.1", "port" => fake.port, "version" => "3.3" })
  end
  let(:remote) do
    create(:point, device: hub, site: site, name: "Controle", capability: "remote", writable: true,
                   address: Tuya::Cloud.remote_points("category" => "wnykq").first["address"].merge("codes" => { "Ligar" => "QUJD" }))
  end
  let(:ac) { create(:device, site: site, name: "Ar Condicionado", driver: "tuya_cloud", external_id: "ac1", address: { "via" => "hub1" }) }
  let(:points) do
    Integrations.add_points(ac, "points" => Tuya::IrAc.points("infrared_ac", "ac1", "hub1"))
    ac.points.reload.index_by { |p| p.address["ir_ac"] }
  end
  let(:fake_transport) do
    klass = Class.new do
      attr_reader :sent
      attr_accessor :codes

      def initialize
        @sent = []
        @codes = []
      end

      def send_code(_point, code) = @sent << code
      def learn(_point) = @codes.shift
      def execute(point, command, value) = Remotes.execute(self, point, command, value.to_s.squish)
    end
    klass.const_set(:IR_FORMAT, "tuya")
    klass.new
  end

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  after { fake.stop }

  # Código Tuya válido (pulsos em µs, 16 bits LE): o último pulso diferencia um do outro.
  def tc(n) = Base64.strict_encode64([ 9000, 4500, 560 + n ].pack("v*"))

  def start!(**choice)
    points
    remote
    described_class.save_choice!(ac, modes: %w[frio], fans: %w[auto], temp_min: 21, temp_max: 23, transport_id: remote.id, **choice)
  end

  def with_fake_transport
    allow(Drivers).to receive(:for).and_call_original
    allow(Drivers).to receive(:for).with(hub).and_return(fake_transport)
  end

  # Aprende pelo job (o job roda na hora; o transporte falso devolve o código da fila dele).
  def learn(key, code)
    fake_transport.codes << code
    cmd = described_class.learn!(ac.reload, key, user: nil)
    ExecuteCommandJob.perform_now(cmd.id)
    cmd.reload
  end

  describe "o que o controle tem" do
    it "vem com Refrigerar, Auto e 18 a 26 °C (10 códigos), Desligar primeiro, e grava a escolha" do
      points
      expect(described_class.choice(ac)).to eq("modes" => %w[frio], "fans" => %w[auto], "temp_min" => 18, "temp_max" => 26)
      expect(described_class.keys(ac).first(3)).to eq([ "off", "frio|auto|18", "frio|auto|19" ])
      expect(described_class.total(ac)).to eq(10)
      expect(described_class.long?(ac)).to be(false)

      start!(modes: %w[frio quente auto], fans: %w[auto baixa média alta], temp_min: 18, temp_max: 26)
      expect(described_class.total(ac.reload)).to eq((3 * 4 * 9) + 1)
      expect(described_class.long?(ac)).to be(true)
      expect(ac.address["ir_learn"]).to include("transport" => remote.id.to_s, "encoding" => "tuya", "modes" => %w[frio quente auto])
      expect(described_class.label("quente|média|22")).to eq("Aquecer, Média, 22 °C")
    end

    it "recusa escolha vazia, faixa invertida e transporte de fora" do
      points
      remote
      expect { described_class.save_choice!(ac, modes: [], fans: %w[auto], temp_min: 18, temp_max: 26, transport_id: remote.id) }.to raise_error(IrClimate::Error, /modo/)
      expect { described_class.save_choice!(ac, modes: %w[frio], fans: %w[x], temp_min: 18, temp_max: 26, transport_id: remote.id) }.to raise_error(IrClimate::Error, /ventilação/)
      expect { described_class.save_choice!(ac, modes: %w[frio], fans: %w[auto], temp_min: 26, temp_max: 18, transport_id: remote.id) }.to raise_error(IrClimate::Error, /faixa/)
      expect { described_class.save_choice!(ac, modes: %w[frio], fans: %w[auto], temp_min: 18, temp_max: 26, transport_id: 0) }.to raise_error(IrClimate::Error, /hub IR/)
      expect(described_class.started?(ac.reload)).to be(false)
    end
  end

  describe "aprender pelo FakeTuyaDevice (study → dp 202)" do
    it "o código do Desligar vai para o aparelho de ar, não para os botões do controle, e o conjunto aprendido passa a valer" do
      start!
      cmd = described_class.learn!(ac.reload, "off", user: nil)
      expect(cmd.command).to eq("learn")
      expect(described_class.step_state(ac.reload, "off")).to eq(:waiting)

      t = Thread.new { ActsAsTenant.with_tenant(tenant) { ExecuteCommandJob.perform_now(cmd.id) } }
      deadline = Time.current + 3
      sleep 0.05 until fake.state["201"].to_s.include?("study") || Time.current > deadline
      fake.push("202" => "Q09ESUdP")
      t.join(5)

      expect(cmd.reload.status).to eq("confirmed")
      expect(remote.reload.address["codes"]).to eq("Ligar" => "QUJD")
      expect(ac.reload.address["ir_learn"]["commands"]).to eq("off" => "Q09ESUdP")
      expect(ac.address).to include("ir_codes" => "learned", "ir_transport" => remote.id.to_s)
      expect(described_class.step_state(ac, "off")).to eq(:received)
      expect(described_class.next_key(ac)).to eq("frio|auto|21")
      expect(Drivers.for(ac)).to be_a(IrClimate::Driver)
    end
  end

  describe "aprender pelo FakeBroadlink" do
    let(:broadlink) { FakeBroadlink.new }
    let(:rm) do
      d = create(:device, site: site, name: "RM da sala", driver: "broadlink", external_id: "rm1",
                          address: { "host" => "127.0.0.1", "port" => broadlink.port, "mac" => "a1b2c3d4e5f6", "devtype" => 0x6026 })
      create(:point, device: d, site: site, name: "Controle", capability: "remote", writable: true, address: {})
    end

    after { broadlink.stop }

    it "guarda o código no formato do Broadlink e o Testar manda o mesmo código de volta" do
      points
      described_class.save_choice!(ac, modes: %w[frio], fans: %w[auto], temp_min: 22, temp_max: 22, transport_id: rm.id)
      cmd = described_class.learn!(ac.reload, "off", user: nil)
      ExecuteCommandJob.perform_now(cmd.id)
      expect(cmd.reload.status).to eq("confirmed")
      learned = Base64.strict_encode64("\x26\x00\x05\x00\x11\x22\x33".b)
      expect(ac.reload.address["ir_learn"]).to include("encoding" => "broadlink", "commands" => { "off" => learned })
      expect(rm.reload.address["codes"]).to be_blank

      test = described_class.test!(ac, "off", user: nil)
      ExecuteCommandJob.perform_now(test.id)
      expect(test.reload.status).to eq("confirmed")
      expect(broadlink.sent).to eq([ "\x26\x00\x05\x00\x11\x22\x33".b ])
    end
  end

  describe "falhar, pular, retomar, refazer e concluir (transporte falso)" do
    before { with_fake_transport }

    it "nenhum código: o passo diz para tentar de novo e nada é gravado" do
      start!
      cmd = learn("off", nil)
      expect(cmd.status).to eq("failed")
      expect(cmd.error).to start_with(Remotes::NO_CODE)
      expect(described_class.step_state(ac.reload, "off")).to eq(:no_code)
      expect(ac.address).not_to include("ir_codes")
    end

    it "falha do comando (hub sem resposta) e pedido repetido enquanto espera" do
      start!
      allow(fake_transport).to receive(:learn).and_raise(Integrations::Error, "O hub não respondeu.")
      cmd = learn("off", nil)
      expect(cmd.status).to eq("failed")
      expect(described_class.step_state(ac.reload, "off")).to eq(:failed)

      waiting = Points::Command.call(remote, "learn", described_class.name(ac, "frio|auto|21"), source: "web")
      described_class.update_state!(ac) { |s| s.merge("pending" => { "key" => "frio|auto|21", "command_id" => waiting.id }) }
      expect { described_class.learn!(ac.reload, "off", user: nil) }.to raise_error(IrClimate::Error, /Espere/)
    end

    it "pula, retoma no primeiro que falta, refaz só um código e conclui pela metade" do
      start!
      learn("off", tc(1))
      described_class.skip!(ac.reload, "frio|auto|21")
      learn("frio|auto|22", tc(22))
      expect(described_class.counts(ac.reload)).to eq("learned" => 2, "skipped" => 1, "missing" => 1, "total" => 4)

      # Sai e volta: a escolha, os pulados e os códigos ficam; vai para o primeiro que falta.
      again = Device.find(ac.id)
      expect(described_class.choice(again)).to include("temp_min" => 21, "temp_max" => 23)
      expect(described_class.next_key(again)).to eq("frio|auto|23")
      expect(described_class.step_state(again, "frio|auto|21")).to eq(:skipped)

      learn("frio|auto|22", tc(222))
      expect(ac.reload.address["ir_learn"]["commands"]).to eq("off" => tc(1), "cool" => { "auto" => { "22" => tc(222) } })

      learn("frio|auto|21", tc(21)) # pulado e depois aprendido sai da lista de pulados
      expect(described_class.skipped(ac.reload)).to eq([])

      described_class.finish!(ac)
      expect(ac.reload.address["ir_learn"]["done"]).to be(true)
      expect(IrClimate.summary(ac)).to include("local" => true, "set_id" => "learned", "set_label" => "Aprendidos no controle (3 de 4)")
    end

    it "sem o Desligar não conclui nem vira o conjunto do ar" do
      start!
      described_class.skip!(ac.reload, "off")
      learn("frio|auto|21", tc(21))
      expect(ac.reload.address).not_to include("ir_codes")
      expect { described_class.finish!(ac) }.to raise_error(IrClimate::Error, /Desligar/)
    end
  end

  describe "o ar com o conjunto aprendido" do
    before { with_fake_transport }

    def command(point, cmd, value = nil)
      record = Points::Command.call(point.reload, cmd, value, source: "web", user: nil)
      ExecuteCommandJob.perform_now(record.id)
      record.reload
    end

    it "os pontos só oferecem o que tem código; liga, muda e desliga com os códigos aprendidos; combinação sem código não cria comando" do
      start!(modes: %w[frio quente], fans: %w[auto alta], temp_min: 21, temp_max: 23)
      learn("off", tc(1))
      learn("frio|auto|22", tc(122))
      learn("frio|auto|23", tc(123))
      learn("quente|alta|23", tc(323))

      expect(points["mode"].reload.options).to eq(%w[frio quente])
      expect(points["wind"].reload.options).to eq(%w[auto alta])
      expect([ points["temp"].reload.min.to_i, points["temp"].max.to_i ]).to eq([ 22, 23 ])

      points["temp"].report!(22)
      expect(command(points["power"], "on").status).to eq("confirmed")
      expect(fake_transport.sent.last).to eq(tc(122))
      expect(command(points["temp"], "set", 23).status).to eq("confirmed")
      expect(fake_transport.sent.last).to eq(tc(123))

      expect { Points::Command.call(points["wind"].reload, "select", "alta", source: "web") }
        .to raise_error(Points::Command::Error, "Sem código para Refrigerar, Alta, 23 °C. Aprenda essa combinação no assistente ou escolha outra.")
      expect { Points::Command.call(points["mode"].reload, "select", "secar", source: "web") }.to raise_error(Points::Command::Error, /Opção inválida/)
      expect(Command.where(point: points["wind"]).count).to eq(0)

      expect(command(points["power"], "off").status).to eq("confirmed")
      expect(fake_transport.sent.last).to eq(tc(1))
    end

    it "desmarcar um modo tira ele do ar sem apagar o código; tirar o conjunto devolve as opções do mapa" do
      start!(modes: %w[frio quente], fans: %w[auto], temp_min: 22, temp_max: 22)
      learn("off", tc(1))
      learn("frio|auto|22", tc(122))
      learn("quente|auto|22", tc(322))
      described_class.save_choice!(ac.reload, modes: %w[frio], fans: %w[auto], temp_min: 22, temp_max: 22, transport_id: remote.id)
      expect(points["mode"].reload.options).to eq(%w[frio])
      expect(ac.reload.address["ir_learn"]["commands"]["heat"]).to be_present
      expect(described_class.climate(ac).modes.keys).to eq(%w[frio])

      IrClimate.clear!(ac)
      expect(points["mode"].reload.options).to eq(%w[frio quente auto ventilar secar])
      expect([ points["temp"].reload.min.to_i, points["temp"].max.to_i ]).to eq([ 16, 30 ])
    end

    it "trocar o transporte por um de outro formato converte o que já foi aprendido" do
      start!(temp_min: 22, temp_max: 22)
      tuya = IrCodes::Convert.call(IrCodes.climate("1382").off, from: "broadlink", to: "tuya")
      learn("off", tuya)
      rm = create(:device, site: site, name: "RM", driver: "broadlink", external_id: "rm1", address: { "host" => "127.0.0.1", "mac" => "a1", "devtype" => 0x6026 })
      rm_remote = create(:point, device: rm, site: site, name: "Controle", capability: "remote", writable: true, address: {})
      described_class.save_choice!(ac.reload, modes: %w[frio], fans: %w[auto], temp_min: 22, temp_max: 22, transport_id: rm_remote.id)
      expect(ac.reload.address["ir_learn"]["encoding"]).to eq("broadlink")
      expect(ac.address["ir_transport"]).to eq(rm_remote.id.to_s)
      back = IrCodes::Convert.call(ac.address["ir_learn"]["commands"]["off"], from: "broadlink", to: "tuya")
      expect(IrCodes::Convert.to_pulses(back, "tuya").size).to eq(IrCodes::Convert.to_pulses(tuya, "tuya").size)
    end
  end
end
