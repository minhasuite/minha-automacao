require "rails_helper"

# Anúncio UDP dos aparelhos Tuya (issues#115): decodificador sem rede, com os
# quadros como o aparelho manda (3.1 em claro na 6666, 3.3/3.4 cifrado na 6667,
# 3.5 no quadro 6699). Pacote inválido vira nil, sem exceção.
RSpec.describe TuyaAnnounce do
  let(:info) { { "ip" => "192.168.68.21", "gwId" => "bf1234567890abcdef", "active" => 2, "encrypt" => true, "productKey" => "keyabc" } }

  it "3.1: quadro 55AA com o JSON em claro" do
    pkt = described_class.build(info.merge("version" => "3.1"), version: "3.1")
    expect(pkt).to include("192.168.68.21")
    expect(described_class.parse(pkt)).to eq("device_id" => "bf1234567890abcdef", "ip" => "192.168.68.21", "version" => "3.1")
  end

  it "3.3 e 3.4: quadro 55AA cifrado com a chave UDP pública" do
    %w[3.3 3.4].each do |v|
      pkt = described_class.build(info.merge("version" => v), version: v)
      expect(pkt).not_to include("192.168.68.21")
      expect(described_class.parse(pkt)).to eq("device_id" => "bf1234567890abcdef", "ip" => "192.168.68.21", "version" => v)
    end
  end

  it "3.5: quadro 6699 com AES-GCM" do
    pkt = described_class.build(info.merge("version" => "3.5"), version: "3.5")
    expect(pkt.unpack1("N")).to eq(0x6699)
    expect(described_class.parse(pkt)).to include("device_id" => "bf1234567890abcdef", "ip" => "192.168.68.21", "version" => "3.5")
  end

  it "quadro real de 3.1 (bytes fixos) decodifica" do
    body = [ 0 ].pack("N") + '{"ip":"10.0.0.7","gwId":"abc","version":"3.1"}'
    head = [ 0x55AA, 0, 0x13, body.bytesize + 8 ].pack("N4")
    pkt = head + body + [ Zlib.crc32(head + body), 0xAA55 ].pack("N2")
    expect(described_class.parse(pkt)).to eq("device_id" => "abc", "ip" => "10.0.0.7", "version" => "3.1")
  end

  it "pacote inválido é ignorado: lixo, curto, CRC errado, GCM adulterado, JSON sem IP ou sem id" do
    good = described_class.build(info, version: "3.3")
    bad_crc = good.dup.tap { |p| p.setbyte(p.bytesize - 6, p.getbyte(p.bytesize - 6) ^ 0xFF) }
    gcm = described_class.build(info, version: "3.5").tap { |p| p.setbyte(40, p.getbyte(40) ^ 1) }
    [ "", "x" * 10, Random.bytes(200), bad_crc, gcm,
      described_class.build({ "gwId" => "abc", "ip" => "999.1.1.1" }, version: "3.1"),
      described_class.build({ "ip" => "10.0.0.1" }, version: "3.1"),
      described_class.build("[1,2]", version: "3.1"),
      described_class.build("{nao json", version: "3.3") ].each do |pkt|
      expect(described_class.parse(pkt)).to be_nil
    end
  end

  it "é Ruby puro: o bin/tuya-udp-watch carrega sem Rails" do
    src = Rails.root.join("app/services/tuya_announce.rb").read
    expect(src).not_to match(/\.(presence|blank\?|present\?)\b|Rails\.|ActiveSupport/)
    expect(Rails.root.join("bin/tuya-udp-watch").read).to include('require_relative "../app/services/tuya_announce"')
  end
end
