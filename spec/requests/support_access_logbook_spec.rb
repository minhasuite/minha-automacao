require "rails_helper"

# issues#133: o Diário do local mostra liberar, encerrar e vencer (com quem fez e o prazo), a entrada do técnico
# ("Entradas") e o cadastro que ele fez no período ("Cadastro"). Só o dono vê a fonte "Acesso técnico".
RSpec.describe "Acesso técnico no Diário" do
  let(:owner) { create(:user, name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let!(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let(:tecnico) { create(:user, tenant: tenant, role: "member", name: "Teste Técnico", email: "tec@ex.com") }

  def logbook(user = owner)
    get "/api/v1/sites/#{casa.id}/logbook", headers: auth_headers(user), params: { period: "7d" }
    data
  end

  it "liberar, entrar, cadastrar, encerrar e vencer aparecem com quem fez e o prazo" do
    first = within(tenant) { SupportAccesses.grant!(by: owner, user: tecnico, site_ids: [ casa.id ], hours: 4) }
    post "/entrar", params: { email: tecnico.email, password: "12345678" }
    post "/locais/#{casa.id}/areas", params: { area: { name: "Teste Oficina" } }
    within(tenant) { SupportAccesses.revoke!(first, by: owner) }

    second = within(tenant) { SupportAccesses.grant!(by: owner, user: tecnico, site_ids: [ casa.id ], hours: 1) }
    items = travel_to(second.expires_at + 1.minute) do
      SupportAccesses.sweep!
      logbook
    end
    support = items.select { |i| i["source"] == "support" }
    expect(support.map { |i| i["state"] }).to contain_exactly("Liberado", "Encerrado", "Liberado", "Venceu")
    expect(support).to all(include("title" => "Teste Técnico"))
    expect(support.find { |i| i["state"] == "Encerrado" }).to include("user" => "Teste Dono")
    expect(support.find { |i| i["state"] == "Venceu" }["user"]).to be_nil
    expect(support.find { |i| i["state"] == "Liberado" }["detail"]).to match(/\Aaté .+ · Casa\z/)
    expect(items).to include(a_hash_including("source" => "logins", "title" => "Teste Técnico"))
    expect(items).to include(a_hash_including("source" => "audit", "title" => "Teste Oficina", "user" => "Teste Técnico"))
  end

  it "a fonte é só do dono do local" do
    within(tenant) { SiteMembership.create!(site: casa, user: tecnico, role: "technician") }
    within(tenant) { SupportAccesses.grant!(by: owner, user: create(:user, tenant: tenant, role: "member"), site_ids: [ casa.id ], hours: 1) }
    expect(logbook(tecnico).map { |i| i["source"] }).not_to include("support")
    expect(logbook.map { |i| i["source"] }).to include("support")
  end
end
