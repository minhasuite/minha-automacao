require "rails_helper"

# Biblioteca aberta de códigos IR (issues#414): os JSON de climate do SmartIR
# como dado, o índice da busca, o mapa de nomes e o conversor de formato.
RSpec.describe IrCodes do
  describe "biblioteca" do
    it "todo arquivo do índice existe, carrega, tem off e pelo menos um modo que o MA reconhece" do
      expect(described_class.index).not_to be_empty
      described_class.index.each do |e|
        path = described_class::ROOT.join("climate", "#{e['id']}.json")
        expect(path).to exist, "falta #{path}"
        set = described_class.climate(e["id"])
        expect(set.off).to be_present
        expect(set.modes).not_to be_empty, "conjunto #{e['id']} sem modo do MA"
        expect(e["encoding"]).to be_in(IrCodes::Convert::FORMATS)
        expect(e["unit"]).to be_in(%w[C F])
        expect(IrCodes::Convert.to_pulses(set.off, e["encoding"])).to all(be_positive)
      end
    end

    it "todo JSON da pasta está no índice, e o README traz a licença MIT com o aviso de copyright" do
      files = Dir[described_class::ROOT.join("climate", "*.json")].map { |f| File.basename(f, ".json") }
      expect(files).to match_array(described_class.index.pluck("id"))
      readme = described_class::ROOT.join("README.md").read
      expect(readme).to include("MIT License", "Copyright (c) 2019 Vassilis Panos", "smartHomeHub/SmartIR")
    end

    it "busca por marca, modelo e id, sem diferença de maiúsculas; modelo desconhecido vira aviso no rótulo" do
      expect(described_class.search("midea").size).to eq(described_class.index.size)
      expect(described_class.search("msy-12hrdn1").pluck("id")).to eq(%w[1382])
      expect(described_class.search("1393").pluck("models")).to eq([ [ "MPPHB-09CRN7-QB6-N" ] ])
      expect(described_class.search("samsung")).to eq([])
      expect(described_class.label(described_class.entry("1380"))).to eq("Midea · modelo não informado (1380)")
      expect(described_class.label(described_class.entry("1382"))).to eq("Midea · MSY-12HRDN1 (1382)")
    end

    it "mapa: nomes do SmartIR viram os valores do MA; o que não casa fica fora" do
      set = described_class.climate("1382")
      expect(set.modes).to eq("frio" => "cool", "quente" => "heat", "auto" => "heat_cool", "secar" => "dry", "ventilar" => "fan_only")
      expect(set.fans("cool")).to eq("auto" => "auto", "baixa" => "low", "média" => "mid", "alta" => "high")
      expect(described_class.climate("1386").fans("cool")).to eq("auto" => "auto") # level1..4 não casam
      expect(described_class.climate("1396").fans("cool")).to eq("auto" => "auto", "baixa" => "Low", "média" => "Medium", "alta" => "High") # Turbo fica fora
    end

    it "conjunto em °F escolhe pelo °C convertido e grava em °C" do
      set = described_class.climate("1389")
      state = set.resolve("mode" => "frio", "wind" => "baixa", "temp" => 23)
      expect(state).to include("temp" => 23, "code" => set.commands.dig("cool", "low", "73"))
    end
  end

  describe IrCodes::Convert do
    # 0x26 IR, sem repetição, 5 bytes: 16 e 32 unidades e 256 unidades (0x00 + 2 bytes big-endian).
    let(:broadlink) { "JgAFABAgAAEA" }
    let(:pulses) { [ 525, 1051, 8406 ] }

    it "Broadlink conhecido vira pulsos em µs e volta igual ao Broadlink" do
      expect(described_class.to_pulses(broadlink, "broadlink")).to eq(pulses)
      expect(described_class.call(broadlink, from: "broadlink", to: "broadlink")).to eq(broadlink)
      expect(described_class.from_pulses(pulses, "broadlink")).to eq(broadlink)
    end

    it "pulsos viram o formato do Tuya: Base64 de inteiros de 16 bits little-endian" do
      expect(described_class.call(broadlink, from: "broadlink", to: "tuya")).to eq("DQIbBNYg")
      expect(Base64.strict_decode64("DQIbBNYg").unpack("v*")).to eq(pulses)
      expect(described_class.to_pulses("DQIbBNYg", "tuya")).to eq(pulses)
    end

    it "um código real da Midea faz a ida e volta Broadlink → Tuya → Broadlink dentro da tolerância de uma unidade" do
      code = IrCodes.climate("1382").commands.dig("cool", "auto", "23")
      original = described_class.to_pulses(code, "broadlink")
      back = described_class.to_pulses(described_class.call(described_class.call(code, from: "broadlink", to: "tuya"), from: "tuya", to: "broadlink"), "broadlink")
      expect(back.size).to eq(original.size)
      # a pausa final (0x00 0x0d 0x05 ≈ 109 ms) passa de 65535 µs e vai cortada no Tuya
      expect(original.last).to be > described_class::MAX_US
      back.zip(original.map { |p| p.clamp(1, described_class::MAX_US) }).each { |a, b| expect((a - b).abs).to be <= described_class::UNIT_US.ceil }
      expect(original.size).to be > 100
    end

    it "Raw do ESPHome (espaço negativo) vira pulsos e volta" do
      expect(described_class.to_pulses("[4400, -4400, 540]", "raw")).to eq([ 4400, 4400, 540 ])
      expect(described_class.from_pulses([ 4400, 4400, 540 ], "raw")).to eq("[4400,-4400,540]")
      expect(described_class.call("[4400, -4400, 540]", from: "raw", to: "tuya")).to eq(Base64.strict_encode64([ 4400, 4400, 540 ].pack("v*")))
    end

    it "pulso acima de 65535 µs é cortado em 65535 no Tuya" do
      expect(Base64.strict_decode64(described_class.from_pulses([ 500, 100_000 ], "tuya")).unpack("v*")).to eq([ 500, 65_535 ])
    end

    it "código vazio ou inválido levanta erro, nunca devolve código" do
      [ [ "", "broadlink" ], [ nil, "tuya" ], [ "não é base64!", "broadlink" ], [ Base64.strict_encode64("xyz"), "broadlink" ],
        [ Base64.strict_encode64("abc"), "tuya" ], [ "[1, \"a\"]", "raw" ], [ "[]", "raw" ] ].each do |code, format|
        expect { described_class.call(code, from: format, to: "tuya") }.to raise_error(IrCodes::Error), "#{format}: #{code.inspect}"
      end
      expect { described_class.call(broadlink, from: "broadlink", to: "pronto") }.to raise_error(IrCodes::Error)
    end
  end
end
