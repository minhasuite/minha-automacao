require "rails_helper"

# issues#124: a nota e o botão "Usar pôr do sol" no editor de automação e nas regras simples.
RSpec.describe "Sugestão do pôr do sol (web)" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa", latitude: -23.55, longitude: -46.63, timezone: "America/Sao_Paulo") } }
  let!(:device) { within(tenant) { create(:device, site: site, name: "Quadro") } }
  let!(:lamp) { within(tenant) { create(:point, device: device, name: "Luz da cozinha", key: "cozinha.luz", writable: true) } }
  let(:helpers) { Rails.application.routes.url_helpers }
  let(:light_at_five) do
    { "triggers" => [ { "type" => "time", "at" => "17:00", "days" => [ 1, 2, 3, 4, 5 ], "id" => "fim_da_tarde" } ], "conditions" => [],
      "actions" => [ { "type" => "command", "point" => lamp.id, "command" => "on" } ] }
  end

  def sign_in(u = user) = post("/entrar", params: { email: u.email, password: "12345678" })
  def member(role) = create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: role) } }

  def published(**attrs)
    within(tenant) { Automation.create!(site: site, name: "Cozinha 17h", draft: light_at_five, **attrs).tap(&:publish!) }
  end

  around { |ex| Rails.cache.clear; ex.run }

  describe "editor de automação" do
    before { sign_in }

    it "mostra a nota com o botão; o botão grava o gatilho do sol só no rascunho, com dias e id" do
      a = published
      get helpers.edit_automation_path(a)
      expect(response.body).to include("Hoje o sol se põe às", "ao pôr do sol -", "Usar pôr do sol")

      patch helpers.draft_automation_path(a), params: { op: "sunset", target: "triggers.0" }
      expect(response).to redirect_to(helpers.edit_automation_path(a, b: "triggers.0", anchor: "b-triggers-0"))
      follow_redirect!
      expect(response.body).to include("Gatilho trocado pelo pôr do sol")
      a.reload
      tr = a.draft["triggers"].sole
      expect(tr).to include("type" => "sun", "event" => "sunset", "days" => [ 1, 2, 3, 4, 5 ], "id" => "fim_da_tarde")
      expect(tr["offset"]).to match(/\A-\d+m\z/)
      expect(a.definition).to eq(light_at_five)
      expect(a.version).to eq(1)
      expect(response.body).not_to include("Usar pôr do sol")

      patch helpers.draft_automation_path(a), params: { op: "sunset", target: "triggers.0" }
      expect(flash[:alert]).to eq("Esse gatilho não tem sugestão do pôr do sol.")
    end

    it "automação de blueprint mostra a nota sem o botão (e o servidor recusa a troca)" do
      bp = within(tenant) { Blueprint.create!(site: site, name: "Luz no horário", domain: "automation", mode: "single", definition: light_at_five) }
      a = published(blueprint: bp)
      get helpers.edit_automation_path(a)
      expect(response.body).to include("Hoje o sol se põe às", "vem de um blueprint")
      expect(response.body).not_to include("Usar pôr do sol")
      patch helpers.draft_automation_path(a), params: { op: "sunset", target: "triggers.0" }
      expect(a.reload.draft).to be_nil
    end

    it "desligar por hora fixa não recebe sugestão" do
      a = published
      within(tenant) { a.update!(draft: light_at_five.merge("actions" => [ { "type" => "command", "point" => lamp.id, "command" => "off" } ])) }
      get helpers.edit_automation_path(a)
      expect(response.body).not_to include("Hoje o sol se põe às")
    end

    it "local sem coordenadas: pede a localização com link para o dono, sem botão" do
      site.update!(latitude: nil, longitude: nil)
      a = published
      get helpers.edit_automation_path(a)
      expect(response.body).to include("Cadastre a localização do local", helpers.edit_site_path(site))
      expect(response.body).not_to include("Usar pôr do sol")
    end

    it "técnico sem papel de administrador do local vê o pedido sem o link" do
      site.update!(latitude: nil, longitude: nil)
      a = published
      sign_in(member("technician"))
      get helpers.edit_automation_path(a)
      expect(response.body).to include("Cadastre a localização do local")
      expect(response.body).not_to include(%(href="#{helpers.edit_site_path(site)}"))
    end
  end

  describe "regras simples" do
    before { sign_in }

    let!(:schedule) do
      within(tenant) { Schedule.create!(site: site, name: "Varanda", point: lamp, command: "on", kind: "time", time_of_day: "17:00", days: (0..6).to_a) }
    end

    it "a agenda que liga luz mostra a nota e abre o formulário já com pôr do sol, sem gravar" do
      get helpers.rules_site_path(site)
      expect(response.body).to include("Hoje o sol se põe às", "Usar pôr do sol")
      expect(response.body).to include(CGI.escapeHTML(helpers.edit_schedule_path(schedule, back: helpers.rules_site_path(site), sol: 1)))

      get helpers.edit_schedule_path(schedule, sol: 1)
      expect(response.body).to include("Preenchido com ao pôr do sol", %(<option selected="selected" value="sunset">))
      offset = within(tenant) { Automations::SunSuggestion.for_schedule(schedule).offset_min }
      expect(response.body).to include(%(value="#{offset}"))
      expect(schedule.reload).to have_attributes(kind: "time", offset_min: 0)

      patch helpers.schedule_path(schedule), params: { schedule: { kind: "sunset", offset_min: offset } }
      expect(schedule.reload).to have_attributes(kind: "sunset", offset_min: offset)
      get helpers.rules_site_path(site)
      expect(response.body).not_to include("Hoje o sol se põe às")
    end

    it "a edição normal da agenda mostra a nota com o botão" do
      get helpers.edit_schedule_path(schedule)
      expect(response.body).to include("Hoje o sol se põe às", "Usar pôr do sol")
      expect(response.body).not_to include("Preenchido com")
    end

    it "sem coordenadas: só o pedido da localização" do
      site.update!(latitude: nil, longitude: nil)
      get helpers.rules_site_path(site)
      expect(response.body).to include("Cadastre a localização do local")
      expect(response.body).not_to include("Usar pôr do sol")
      get helpers.edit_schedule_path(schedule, sol: 1)
      expect(response.body).not_to include("Preenchido com")
    end
  end

  it "Saúde mostra o item com o link para o editor" do
    a = published
    within(tenant) { a.update!(enabled: true) }
    sign_in
    get "/configuracoes/saude"
    expect(response.body).to include("Luzes com hora fixa", "Cozinha 17h", helpers.edit_automation_path(a))
  end
end
