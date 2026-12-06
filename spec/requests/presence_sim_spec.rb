require "rails_helper"

# issues#131: tela da presença simulada (formulário, estados e o painel com o plano e as ações).
RSpec.describe "Presença simulada na web" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }
  let(:dev) { within(tenant) { create(:device, site: site, name: "Interruptores") } }

  before { post("/entrar", params: { email: user.email, password: "12345678" }) }

  def light(name, **attrs) = within(tenant) { create(:point, device: dev, site: site, name: name, capability: "onoff", writable: true, value: false, **attrs) }

  it "local sem luz: estado vazio; sem pessoas: automático travado com o motivo" do
    get "/locais/#{site.id}/helpers/novo", params: { tipo: "presence_sim" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Novo helper: Presença simulada", "Nenhuma luz que receba comando neste local.", "Automático indisponível")
    expect(response.body).to match(/disabled="disabled" type="radio" value="auto"/)
    expect(response.body).to include('value="18:00"', 'value="06:00"') # sem coordenadas: janela por hora
  end

  it "lista as luzes com a crítica travada e recusa crítico e lista vazia com erro no formulário" do
    sala = light("Sala")
    sirene = light("Sirene", risk: "critical")
    get "/locais/#{site.id}/helpers/novo", params: { tipo: "presence_sim" }
    expect(response.body).to include("Sala", "Sirene", "Crítico")
    expect(response.body).to match(/id="l_#{sirene.id}"[^>]*disabled|disabled[^>]*id="l_#{sirene.id}"/)

    post "/locais/#{site.id}/helpers", params: { tipo: "presence_sim", helper: { name: "Férias", lights: [ "", sirene.id ], after: "18:00", before: "06:00" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("Ponto crítico não entra na presença simulada: Sirene.")
    post "/locais/#{site.id}/helpers", params: { tipo: "presence_sim", helper: { name: "Férias", lights: [ "" ] } }
    expect(response.body).to include("Escolha ao menos uma luz.")

    post "/locais/#{site.id}/helpers", params: { tipo: "presence_sim", helper: { name: "Férias", lights: [ "", sala.id ], activation: "manual", weeks: "4", jitter_min: "10", after: "18:00", before: "06:00" } }
    expect(response).to redirect_to("/locais/#{site.id}/helpers")
    follow_redirect!
    expect(response.body).to include("Férias", "1 luz · Manual · 18:00 → 06:00")
  end

  it "a página do helper mostra o plano, o motivo de quem ficou de fora e as últimas ações; liga pelo comando do ponto" do
    sala = light("Sala")
    quarto = light("Quarto")
    within(tenant) do
      %w[2026-11-23 2026-11-16 2026-11-09].each do |d|
        Reading.insert_all!([ { point_id: sala.id, at: Time.zone.parse("#{d} 19:00 -03:00"), value: 1 },
                              { point_id: sala.id, at: Time.zone.parse("#{d} 22:00 -03:00"), value: 0 } ], returning: false)
      end
    end
    travel_to(Time.zone.parse("2026-11-30 18:00 -03:00")) do
      post "/locais/#{site.id}/helpers", params: { tipo: "presence_sim", helper: { name: "Férias", lights: [ "", sala.id, quarto.id ], jitter_min: "0", after: "18:00", before: "06:00" } }
      helper = within(tenant) { site.points.find_by!(helper: "presence_sim") }
      post "/pontos/#{helper.id}/comando", params: { command: "on" }
      expect(within(tenant) { helper.reload.value }).to be(true)
      get "/helpers/#{helper.id}/editar"
      expect(response.body).to include("Plano de", "19:00–22:00", "Sem histórico suficiente: dado em 0 de 2 semanas.",
                                       "1 luz ficou de fora por falta de histórico.", "Últimas ações", "Modo ligado")
    end
    travel_to(Time.zone.parse("2026-11-30 19:00 -03:00")) do
      HelperTypes.tick(Time.current)
      helper = within(tenant) { site.points.find_by!(helper: "presence_sim") }
      get "/helpers/#{helper.id}/editar"
      expect(response.body).to include("Acender · Sala", "Enviado")
    end
  end
end
