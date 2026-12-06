require "rails_helper"

# issues#118: o nome que a ponte publica (label) não se repete na mesma ponte e local.
RSpec.describe BridgeExposure do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site) } }
  let(:device) { within(tenant) { create(:device, site: site, name: "Sala", driver: "virtual") } }
  let(:luz) { within(tenant) { create(:point, device: device, site: site, name: "Luz") } }
  let(:abajur) { within(tenant) { create(:point, device: device, site: site, name: "Abajur") } }

  def expose(point, name: nil, bridge: "matter", on: site) = within(tenant) { described_class.new(site: on, point: point, bridge: bridge, name: name) }

  before { within(tenant) { described_class.create!(site: site, point: luz, bridge: "matter", name: "Luz do salão") } }

  it "recusa nome repetido na mesma ponte, sem diferença de acento e caixa, com o nome na mensagem" do
    e = expose(abajur, name: "LUZ DO SALAO")
    expect(within(tenant) { e.valid? }).to be(false)
    expect(e.errors.full_messages.to_sentence).to include("LUZ DO SALAO")
  end

  it "compara o nome vazio pelo nome do ponto" do
    other = within(tenant) { create(:point, device: device, site: site, name: "Luz do Salão") }
    expect(within(tenant) { expose(other).valid? }).to be(false)
    expect(within(tenant) { expose(other, name: "Outra").valid? }).to be(true)
  end

  it "aceita o mesmo nome noutra ponte ou noutro local" do
    expect(within(tenant) { expose(abajur, name: "Luz do salão", bridge: "homekit").valid? }).to be(true)
    casa2 = within(tenant) { create(:site) }
    d2 = within(tenant) { create(:device, site: casa2, driver: "virtual") }
    p2 = within(tenant) { create(:point, device: d2, site: casa2, name: "X") }
    expect(within(tenant) { expose(p2, name: "Luz do salão", on: casa2).valid? }).to be(true)
  end

  it "o próprio registro não conta como repetido" do
    e = within(tenant) { described_class.find_by(point: luz) }
    expect(within(tenant) { e.valid? }).to be(true)
  end
end
