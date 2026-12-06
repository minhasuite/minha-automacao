require "rails_helper"

# Resumo diário, parte "Aparelhos instáveis" (Notifications::Digest::Unstable): quem caiu e voltou ou reiniciou
# nas últimas 24 h, pela mesma contagem da Saúde dos aparelhos (Diagnostics::Drops), só nos locais que a pessoa vê.
RSpec.describe Notifications::Digest::Unstable do
  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let(:loja) { within(tenant) { create(:site, name: "Loja") } }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def dev(site, name)
    d = create(:device, site: site, name: name, driver: "virtual", status: "online", last_seen_at: Time.current)
    create(:point, device: d, site: site, name: "#{name} estado", capability: "onoff")
    d
  end

  def drop(device, at, minutes: 5)
    p = device.points.first
    Event.create!(site: device.site, point: p, kind: "quality", payload: { "from" => "good", "to" => "unavailable" }, at: at)
    Event.create!(site: device.site, point: p, kind: "quality", payload: { "from" => "unavailable", "to" => "good" }, at: at + minutes.minutes)
  end

  def reboot(device, values)
    p = create(:point, device: device, site: device.site, name: "#{device.name} ligado há", capability: "measure", unit: "h", address: { "field" => "uptime" })
    Reading.insert_all!(values.each_with_index.map { |v, i| { point_id: p.id, at: 20.hours.ago + i.hours, value: v } }, returning: false)
  end

  def parts(user = owner) = Notifications::Digest.build(user).to_h { |p| [ p["key"], p["lines"] ] }

  it "sem queda nem reinício a parte não aparece" do
    dvr = dev(casa, "DVR")
    drop(dvr, 3.days.ago) # fora das 24 h
    drop(dvr, 2.hours.ago, minutes: 0.2) # queda curta
    expect(parts).not_to have_key("unstable")
  end

  it "lista quem caiu ou reiniciou com 1 ou mais vezes, até 4 nomes e \"e mais N\"" do
    dvr = dev(casa, "DVR")
    3.times { |i| drop(dvr, 10.hours.ago + i.hours) }
    reboot(dev(casa, "Roteador"), [ 30, 31, 0.5 ])
    %w[Alfa Beta Gama Delta].each_with_index { |n, i| drop(dev(casa, n), 5.hours.ago + i.minutes) }
    expect(parts["unstable"]).to eq([ "Aparelhos instáveis: DVR caiu 3 vezes, Alfa caiu 1 vez, Beta caiu 1 vez, Delta caiu 1 vez e mais 2" ])
    expect(described_class.label).to eq("Aparelhos instáveis")
  end

  it "conta o reinício no lugar da queda do mesmo aparelho" do
    router = dev(casa, "Roteador")
    reboot(router, [ 30, 0.5 ])
    drop(router, 5.hours.ago)
    expect(parts["unstable"]).to eq([ "Aparelhos instáveis: Roteador reiniciou 1 vez" ])
  end

  it "só os locais que a pessoa vê" do
    drop(dev(casa, "DVR"), 3.hours.ago)
    drop(dev(loja, "Balança"), 3.hours.ago)
    member = create(:site_membership, site: loja, user: create(:user, tenant: tenant, role: "member")).user
    expect(parts(member)["unstable"]).to eq([ "Aparelhos instáveis: Balança caiu 1 vez" ])
    expect(described_class.lines(owner, [ casa ], (24.hours.ago)..Time.current)).to eq([ "Aparelhos instáveis: DVR caiu 1 vez" ])
  end
end
