require "rails_helper"

# issues#364: segurar para confirmar (componentes-ui v1.88.0). Excluir automação/script e cena (formulário comum das
# primitivas) é o Ss::HoldToConfirmComponent, sem data-turbo-confirm; acionar ponto crítico abre a caixa com o segurar
# (data-turbo-confirm-hold), também com o texto próprio do ponto; o sensível segue com a caixa de um toque. Pelo app
# (AppScreen), o segurar vira o submit de sempre com o confirm preenchido e hold: true.
RSpec.describe "Segurar para confirmar", type: :request do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:dev) { within(tenant) { create(:device, site: site, name: "Garagem", driver: "virtual") } }
  let(:html) { Nokogiri::HTML(response.body) }

  def point(**attrs) = within(tenant) { create(:point, device: dev, site: site, **attrs) }

  before do
    Onboarding.finish!(tenant)
    post "/entrar", params: { email: user.email, password: "12345678" }
  end

  describe "excluir" do
    it "automação: segurar (o nome é o título da página), sem data-turbo-confirm no excluir" do
      auto = within(tenant) { site.automations.create!(name: "Luz ao anoitecer") }
      get "/automacoes/#{auto.id}/editar"
      expect(response).to have_http_status(:ok)
      form = html.at_css("form.ss-hold-form[action='/automacoes/#{auto.id}']")
      expect(form).to be_present
      expect(form.at_css("input[name=_method][value=delete]")).to be_present
      expect(form["data-turbo-confirm"]).to be_nil
      hold = form.at_css("button.ss-hold-confirm.is-danger[type=button]")
      expect(hold["data-ss-hold-confirm-label-value"]).to eq("Segure para excluir")
      expect(hold["data-app-confirm"]).to include("Luz ao anoitecer")
      expect(html.css("[data-turbo-confirm]").select { |e| e["action"].to_s == "/automacoes/#{auto.id}" }).to be_empty
    end

    it "o segurar envia o DELETE de sempre" do
      auto = within(tenant) { site.automations.create!(name: "Apagar") }
      expect { delete "/automacoes/#{auto.id}" }.to change { within(tenant) { Automation.count } }.by(-1)
    end

    it "cena: segurar no formulário comum das primitivas, com o back" do
      lamp = point(name: "Luz", capability: "onoff")
      scene = within(tenant) { site.scenes.create!(name: "Noite", items: [ { "point_id" => lamp.id, "command" => "off" } ]) }
      get "/cenas/#{scene.id}/editar", params: { back: "/locais/#{site.id}/cenas" }
      expect(response).to have_http_status(:ok)
      form = html.at_css("form.ss-hold-form[action='/cenas/#{scene.id}']")
      expect(form.at_css("input[name=_method][value=delete]")).to be_present
      expect(form.at_css("input[name=back]")["value"]).to eq("/locais/#{site.id}/cenas")
      expect(form["data-turbo-confirm"]).to be_nil
      expect(form.at_css("button.ss-hold-confirm")["data-ss-hold-confirm-label-value"]).to eq("Segure para excluir Noite")
    end

    it "nos três idiomas" do
      { "en" => "Hold to delete X", "es" => "Mantén pulsado para eliminar X" }.each do |loc, texto|
        I18n.with_locale(loc) { expect(ApplicationController.helpers.t("hold_confirm.delete_named", name: "X")).to eq(texto) }
      end
    end
  end

  describe "acionar ponto" do
    it "crítico: a caixa com o segurar (página do ponto e lista do local), também com texto próprio" do
      gate = point(name: "Portão", capability: "gate", risk: "critical", confirm: "Abrir o portão da rua?", writable: true)
      get "/pontos/#{gate.id}"
      expect(response).to have_http_status(:ok)
      forms = html.css("form[action='/pontos/#{gate.id}/comando'][data-turbo-confirm]")
      expect(forms).not_to be_empty
      forms.each do |f|
        expect(f["data-turbo-confirm"]).to eq("Abrir o portão da rua?")
        expect(f["data-turbo-confirm-hold"]).to eq("true")
        expect(f["data-turbo-confirm-button"]).to eq("Segure para acionar")
        expect(f["data-turbo-confirm-tone"]).to eq("warn")
      end
    end

    it "crítico liga/desliga (chave e tile): segurar no form da chave" do
      siren = point(name: "Sirene", capability: "onoff", risk: "critical", writable: true)
      helpers = ApplicationController.helpers
      data = helpers.point_confirm_data(siren)
      expect(data).to include(turbo_confirm_hold: "true", turbo_confirm_button: "Segure para acionar")
      expect(helpers.confirm_hold_opts(data)).to eq(confirm_hold: "Segure para acionar", confirm_tone: :warn)
      tile = ApplicationController.render(Ss::DeviceTileComponent.new(name: "Sirene", toggle_url: "/x", confirm: data[:turbo_confirm], **helpers.confirm_hold_opts(data)), layout: false)
      expect(Nokogiri::HTML(tile).at_css("form.ss-device-toggle-form")["data-turbo-confirm-hold"]).to eq("true")
    end

    it "sensível: a caixa de um toque (sem o segurar)" do
      gate = point(name: "Portão", capability: "gate", risk: "sensitive", writable: true)
      data = ApplicationController.helpers.point_confirm_data(gate)
      expect(data[:turbo_confirm]).to be_present
      expect(data).not_to have_key(:turbo_confirm_hold)
      get "/pontos/#{gate.id}"
      expect(html.css("[data-turbo-confirm-hold]")).to be_empty
      expect(html.css("form[action='/pontos/#{gate.id}/comando'][data-turbo-confirm]")).not_to be_empty
    end

    it "normal sem texto: sem caixa" do
      expect(ApplicationController.helpers.point_confirm_data(point(name: "Luz"))).to eq({})
    end

    it "painel: o ponto crítico no dw_confirm também segura" do
      h = ApplicationController.helpers
      expect(h.dw_confirm("risk" => "critical", "name" => "Portão")).to include(turbo_confirm_hold: "true")
      expect(h.dw_confirm("risk" => "sensitive", "name" => "Portão")).not_to have_key(:turbo_confirm_hold)
    end
  end

  describe "app (AppScreen)" do
    def screen(path) = get("/api/v1/screen", params: { path: path }, headers: auth_headers(user))
    def walk(blocks, &) = blocks.each { |b| yield b; walk(Array(b["c"]), &) }
    def all_blocks = [].tap { |out| walk(response.parsed_body.dig("data", "page", "blocks") + response.parsed_body.dig("data", "page", "actions").to_a) { |b| out << b } }

    it "excluir automação vira form/submit com confirm e hold: true (app antigo cai no confirm)" do
      auto = within(tenant) { site.automations.create!(name: "Luz ao anoitecer") }
      screen("/automacoes/#{auto.id}/editar")
      form = all_blocks.find { |b| b["t"] == "form" && b["action"] == "/automacoes/#{auto.id}" && b["method"] == "delete" }
      expect(form).to be_present
      submit = [].tap { |out| walk(form["c"]) { |b| out << b if b["t"] == "submit" } }.first
      expect(submit).to include("s" => "Segure para excluir", "kind" => "danger", "hold" => true)
      expect(submit["confirm"]).to include("Luz ao anoitecer")
    end

    it "excluir cena idem" do
      lamp = point(name: "Luz", capability: "onoff")
      scene = within(tenant) { site.scenes.create!(name: "Noite", items: [ { "point_id" => lamp.id, "command" => "off" } ]) }
      screen("/cenas/#{scene.id}/editar")
      form = all_blocks.find { |b| b["t"] == "form" && b["action"] == "/cenas/#{scene.id}" && b["method"] == "delete" }
      submit = [].tap { |out| walk(form["c"]) { |b| out << b if b["t"] == "submit" } }.first
      expect(submit).to include("hold" => true, "kind" => "danger")
      expect(submit["confirm"]).to be_present
    end
  end
end
