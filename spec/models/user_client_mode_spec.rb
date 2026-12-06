require "rails_helper"

# issues#126: User#client_mode? liga a casca enxuta para quem não é técnico nem dono em nenhum local.
RSpec.describe User, "#client_mode?" do
  let(:owner) { create(:user, email: "teste-dono-cm@ex.com") }
  let(:tenant) { owner.tenant }
  let!(:casa) { within(tenant) { create(:site, name: "Teste Casa CM") } }
  let!(:loja) { within(tenant) { create(:site, name: "Teste Loja CM") } }

  def person(role = "member") = create(:user, tenant: tenant, role: role)
  def give(user, site, role, **attrs) = within(tenant) { create(:site_membership, site: site, user: user, role: role, **attrs) }

  it "liga para viewer, guest, operator e resident; desliga para technician e owner do local" do
    { "viewer" => true, "guest" => true, "operator" => true, "resident" => true, "technician" => false, "owner" => false }.each do |role, expected|
      user = person.tap { |u| give(u, casa, role) }
      expect(user.client_mode?).to be(expected), "papel #{role}"
    end
  end

  it "dono e administrador da instalação nunca estão no modo cliente, nem com papel de morador" do
    admin = person("admin").tap { |u| give(u, casa, "resident") }
    expect(owner.client_mode?).to be false
    expect(admin.client_mode?).to be false
  end

  it "sem papel nenhum segue no modo completo" do
    expect(person.client_mode?).to be false
  end

  it "misto (morador num local, técnico noutro) fica no modo completo" do
    user = person.tap { |u| give(u, casa, "resident") }
    give(user, loja, "technician")
    expect(user.reload.client_mode?).to be false
  end

  it "papel vencido não conta" do
    user = person.tap { |u| give(u, casa, "resident") }
    give(user, loja, "technician", expires_at: 1.day.ago)
    expect(user.client_mode?).to be true
  end

  it "guarda por pedido e o reload relê" do
    user = person.tap { |u| give(u, casa, "resident") }
    expect(user.client_mode?).to be true
    give(user, loja, "technician")
    expect(user.client_mode?).to be true # guardado
    expect(user.reload.client_mode?).to be false
  end
end
