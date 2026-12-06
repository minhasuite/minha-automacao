require "rails_helper"

# Aparelhos homologados (issues#130): config/homologacao.yml lido, validado e completado com o universo de drivers e
# integrações (docs/aparelhos-homologados.md).
RSpec.describe Homologacao do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:today) { Date.new(2026, 12, 6) }
  let(:casa) { { "chave" => "tuya_local", "modelo" => "tomada", "status" => "testado_em_casa", "data" => "2026-11-09", "onde" => "casa piloto hdx-ma", "obs" => "liga e desliga" } }

  after { FileUtils.rm_rf(dir) }

  def write(rows)
    dir.join("h.yml").tap { |f| f.write({ "aparelhos" => rows }.to_yaml) }
  end

  def load(rows) = described_class.entries(write(rows), today: today)

  it "o universo: drivers sem o virtual + a chave de cada plugin, com o título do plugin como nome" do
    u = described_class.universe
    expect(u.keys).to include("tuya_local", "tuya_cloud", "go2rtc", "xiaomi_miot", "tuya", "tapo", "zigbee2mqtt")
    expect(u.keys).not_to include("virtual")
    expect(u.keys).to include(*Integrations.plugins.map(&:key))
    expect(u["tuya"]).to eq(Integrations.plugin("tuya").title)
    expect(u["go2rtc"]).to eq("go2rtc")
  end

  it "chave sem linha vira nao_testado com modelo 'qualquer'; a com linha fica como está" do
    list = load([ casa ])
    tuya = list.select { |e| e.key == "tuya_local" }
    expect(tuya.map(&:model)).to eq([ "tomada" ])
    expect(tuya.first).to have_attributes(status: "testado_em_casa", tested_on: Date.new(2026, 11, 9), where: "casa piloto hdx-ma", note: "liga e desliga")
    hue = list.find { |e| e.key == "hue" }
    expect(hue).to have_attributes(status: "nao_testado", model: "qualquer", tested_on: nil)
    expect(list.map(&:key)).not_to include("virtual")
    expect(list.map(&:key).uniq).to match_array(described_class.universe.keys)
  end

  it "nao_testado pode vir sem data; so_simulador com data e sem onde" do
    list = load([ { "chave" => "mqtt", "modelo" => "Mosquitto", "status" => "so_simulador", "data" => Date.new(2026, 11, 1) },
                  { "chave" => "hue", "modelo" => "Bridge v2", "status" => "nao_testado" } ])
    expect(list.find { |e| e.key == "mqtt" }).to have_attributes(status: "so_simulador", where: nil)
    expect(list.find { |e| e.key == "hue" }).to have_attributes(model: "Bridge v2", tested_on: nil)
  end

  {
    "chave fora do universo" => [ { "chave" => "nao_existe" }, /não é driver nem integração/ ],
    "o driver interno virtual" => [ { "chave" => "virtual" }, /não é driver nem integração/ ],
    "status inválido" => [ { "status" => "testado" }, /status "testado" inválido/ ],
    "data no futuro" => [ { "data" => "2026-12-07" }, /no futuro/ ],
    "data fora do formato" => [ { "data" => "09/11/2026" }, /AAAA-MM-DD/ ],
    "testado_em_casa sem data" => [ { "data" => nil }, /exige a data/ ],
    "testado_em_casa sem onde" => [ { "onde" => "" }, /exige onde testou/ ],
    "so_simulador sem data" => [ { "status" => "so_simulador", "data" => nil }, /exige a data/ ],
    "sem modelo" => [ { "modelo" => " " }, /falta o modelo/ ],
    "campo desconhecido" => [ { "nota" => "x" }, /campo desconhecido nota/ ]
  }.each do |caso, (change, msg)|
    it "quebra com #{caso}" do
      expect { load([ casa.merge(change) ]) }.to raise_error(Homologacao::Error, msg)
    end
  end

  it "quebra sem a lista aparelhos e com YAML inválido" do
    f = dir.join("x.yml")
    f.write("outra: 1\n")
    expect { described_class.entries(f) }.to raise_error(Homologacao::Error, /falta a lista/)
    f.write("aparelhos: [\n")
    expect { described_class.entries(f) }.to raise_error(Homologacao::Error, /YAML inválido/)
  end

  it "filtra por status e busca no nome, na chave e no modelo" do
    list = load([ casa ])
    expect(described_class.filter(list, status: "testado_em_casa").map(&:key)).to eq([ "tuya_local" ])
    expect(described_class.filter(list, status: "outro").size).to eq(list.size)
    expect(described_class.filter(list, q: "TOMADA").map(&:key)).to eq([ "tuya_local" ])
    expect(described_class.filter(list, status: "so_simulador", q: "tomada")).to be_empty
  end

  it "o config/homologacao.yml do repositório carrega sem erro e respeita a regra da casa piloto" do
    list = described_class.entries
    expect(list.map(&:key).uniq).to match_array(described_class.universe.keys)
    casa_piloto = list.select { |e| e.status == "testado_em_casa" }
    expect(casa_piloto).not_to be_empty
    expect(casa_piloto).to all(have_attributes(where: be_present, tested_on: be_present))
  end
end
