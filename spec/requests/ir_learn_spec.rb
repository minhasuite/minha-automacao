require "rails_helper"

# Assistente de aprender o ar IR botão a botão (issues#415) na web, no app
# (a mesma tela pelo /api/v1/screen) e na API de comando: entrada pelo
# cadastro do ar IR, escolha, aprender pela fila, estados, concluir, papéis e a
# combinação sem código (422). O transporte é falso; nada sai para um ar de verdade.
RSpec.describe "Ar IR: aprender os códigos botão a botão (web, app e API)" do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:hub) { within(tenant) { create(:device, site: site, name: "SKH | Controle Remoto", driver: "tuya_local", external_id: "hub1", address: { "host" => "10.0.0.9" }) } }
  let!(:remote) do
    within(tenant) { create(:point, device: hub, site: site, name: "Controle", capability: "remote", writable: true, address: Tuya::Cloud.remote_points("category" => "wnykq").first["address"]) }
  end
  let(:ac) { within(tenant) { create(:device, site: site, name: "Ar Condicionado", driver: "tuya_cloud", external_id: "ac1", address: { "via" => "hub1" }) } }
  let(:url) { "/dispositivos/#{ac.id}/ar-ir/aprender" }
  let(:transport) do
    klass = Class.new do
      attr_accessor :codes
      attr_reader :sent

      def initialize
        @codes = []
        @sent = []
      end

      def learn(_point) = @codes.shift
      def send_code(_point, code) = @sent << code
      def execute(point, command, value) = Remotes.execute(self, point, command, value.to_s.squish)
    end
    klass.const_set(:IR_FORMAT, "tuya")
    klass.new
  end

  around { |ex| within(tenant) { ex.run } }

  before do
    Integrations.add_points(ac, "points" => Tuya::IrAc.points("infrared_ac", "ac1", "hub1"))
    allow(Drivers).to receive(:for).and_call_original
    allow(Drivers).to receive(:for).with(hub).and_return(transport)
  end

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })
  def tc(n) = Base64.strict_encode64([ 9000, 4500, 560 + n ].pack("v*"))
  # O pedido web só põe o comando na fila; aqui o job roda (os pendentes, na ordem).
  def run_last_command = Command.where(status: "pending").order(:created_at).each { |c| ExecuteCommandJob.perform_now(c.id) }
  def last_command = Command.order(:created_at).last

  def member(role)
    create(:user, tenant: tenant, role: "member").tap { |u| SiteMembership.create!(site: site, user: u, role: role) if role }.then { |u| modo_completo!(u) }
  end

  def choose!(temp_max: 19)
    patch url, params: { transport_id: remote.id, modes: %w[frio], fans: %w[auto], temp_min: 18, temp_max: temp_max }
  end

  describe "web" do
    it "entra pelo cadastro do ar IR, marca o que o controle tem e vê o total antes de começar" do
      sign_in
      get "/dispositivos/#{ac.id}"
      expect(response.body).to include("Meu modelo não está na lista", url)

      get url
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("O que o controle tem", "Refrigerar", "Aquecer", "Ventilação", "Auto", "18 °C", "26 °C", "são 10 códigos")

      patch url, params: { transport_id: remote.id, modes: %w[frio quente auto], fans: %w[auto baixa média alta], temp_min: 18, temp_max: 26 }
      expect(response).to redirect_to(url)
      follow_redirect!
      expect(response.body).to include("Pronto: 109 códigos para aprender.", "São 109 códigos", "3 × 4 × 9 + 1", "Passa de 60 códigos e vai demorar")
      expect(response.body).to include("Código 1 de 109: Desligar", "Primeiro código", "Aprender", "Pular", "Voltar")

      patch url, params: { transport_id: remote.id, modes: [], fans: %w[auto], temp_min: 18, temp_max: 26 }
      expect(flash[:alert]).to eq("Marque ao menos um modo.")
    end

    it "aprende pela fila: esperando (a tela recarrega), recebido, testar, refazer, nenhum código, falha e pular" do
      sign_in
      choose!
      transport.codes << tc(1)
      post "#{url}/codigo", params: { key: "off" }
      expect(response).to redirect_to("#{url}?passo=off")
      expect(last_command).to have_attributes(point_id: remote.id, command: "learn", status: "pending", value: "ar-ir:#{ac.id}:off")
      get "#{url}?passo=off"
      expect(response.body).to include("Esperando o controle", 'data-controller="ss-reload"')

      post "#{url}/codigo", params: { key: "frio|auto|18" }
      expect(flash[:alert]).to include("Espere o código anterior")

      run_last_command
      get "#{url}?passo=off"
      expect(response.body).to include("Código recebido.", "Testar", "Refazer", "Próximo")
      expect(response.body).not_to include('data-controller="ss-reload"')
      expect(ac.reload.address).to include("ir_codes" => "learned")

      post "#{url}/testar", params: { key: "off" }
      expect(flash[:notice]).to eq("Código mandado. Confira se o ar respondeu.")
      run_last_command
      expect(last_command).to have_attributes(command: "send", status: "confirmed")
      expect(transport.sent).to eq([ tc(1) ])

      transport.codes << tc(2) # refazer substitui só esse código
      post "#{url}/codigo", params: { key: "off" }
      run_last_command
      expect(ac.reload.address.dig("ir_learn", "commands")).to eq("off" => tc(2))

      post "#{url}/codigo", params: { key: "frio|auto|18" } # o controle não mandou nada
      run_last_command
      get "#{url}?passo=frio|auto|18"
      expect(response.body).to include("Nenhum código recebido. Aponte o controle e tente de novo.", "Tentar de novo")

      allow(transport).to receive(:learn).and_raise(Integrations::Error, "O hub não respondeu.")
      post "#{url}/codigo", params: { key: "frio|auto|18" }
      run_last_command
      get "#{url}?passo=frio|auto|18"
      expect(response.body).to include("O comando falhou", "O hub não aprendeu: O hub não respondeu.")

      post "#{url}/pular", params: { key: "frio|auto|18" }
      expect(response).to redirect_to("#{url}?passo=frio%7Cauto%7C19")
    end

    it "retoma no primeiro que falta, mostra a lista e conclui; sem o Desligar o Concluir fica parado" do
      sign_in
      choose!
      get url
      expect(response.body).to include("Aprenda o código de Desligar para concluir.")
      post "#{url}/concluir"
      expect(flash[:alert]).to eq("Aprenda o código de Desligar antes de concluir.")

      post "#{url}/pular", params: { key: "off" }
      transport.codes << tc(18)
      post "#{url}/codigo", params: { key: "frio|auto|18" }
      run_last_command
      get url # sai e volta: vai para o primeiro que falta
      expect(response.body).to include("Código 3 de 3: Refrigerar, Auto, 19 °C", "Aprendidos: 1 · pulados: 1 · faltam: 1", "Todos os códigos")

      transport.codes << tc(1)
      post "#{url}/codigo", params: { key: "off" }
      run_last_command
      post "#{url}/pular", params: { key: "frio|auto|19" }
      follow_redirect!
      expect(response.body).to include("Nenhum código faltando (aprendidos: 2, pulados: 1).", "1 código pulado")

      post "#{url}/concluir"
      expect(response).to redirect_to("/dispositivos/#{ac.id}#ar-ir")
      follow_redirect!
      expect(response.body).to include("Pronto: o ar usa os 2 códigos aprendidos.", "Aprendidos no controle (2 de 3)", "Abrir o assistente de aprender")
    end

    it "aparelho sem sinal mostra o erro no passo" do
      sign_in
      choose!
      remote.report!(remote.value, quality: "unavailable")
      get url
      expect(response.body).to include("Hub sem sinal", "SKH | Controle Remoto · Controle está fora da rede")
    end

    it "sem hub que aprende no local: o passo 1 avisa e o cadastro não oferece o assistente" do
      sign_in
      remote.destroy!
      get url
      expect(response.body).to include("Nenhum hub IR neste local")
      get "/dispositivos/#{ac.id}"
      expect(response.body).not_to include("Meu modelo não está na lista")
    end

    it "papéis: sem papel no local = 404, morador é recusado como no cadastro, técnico aprende; aparelho que não é ar = 404" do
      sign_in(member(nil))
      get url
      expect(response).to have_http_status(:not_found)
      post "#{url}/codigo", params: { key: "off" }
      expect(response).to have_http_status(:not_found)

      sign_in(member("resident"))
      get "/dispositivos/#{ac.id}"
      expect(response.body).not_to include("Meu modelo não está na lista")
      get url
      expect(response).to redirect_to(root_path).or have_http_status(:forbidden)
      choose!
      expect(ac.reload.address).not_to include("ir_learn")
      post "#{url}/codigo", params: { key: "off" }
      expect(Command.count).to eq(0)

      sign_in(member("technician"))
      choose!
      expect(ac.reload.address["ir_learn"]).to include("modes" => %w[frio])
      get "/dispositivos/#{hub.id}/ar-ir/aprender"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "app (/api/v1/screen)" do
    let(:known) { %w[heading para badge icon image qr card row col list item table details code divider link form field submit subnav frame poll reload] }

    def screen(path) = get("/api/v1/screen", params: { path: path }, headers: auth_headers(owner))
    def submit(path, fields) = post("/api/v1/screen", params: { path: path, method: "post", fields: fields }, headers: auth_headers(owner), as: :json)
    def walk(blocks, &) = blocks.each { |b| yield b; walk(Array(b["c"]), &); Array(b["rows"]).flatten.each { |c| walk(Array(c), &) } if b["rows"] }

    def types
      page = response.parsed_body.dig("data", "page")
      [].tap { |out| walk(page["blocks"] + page["actions"].to_a) { |b| out << b["t"] } }
    end

    it "a tela do assistente sai só com blocos que o app conhece, a espera vira reload e aprender passa pelo mesmo controlador" do
      screen(url)
      expect(response).to have_http_status(:ok)
      expect(types - known).to eq([])
      expect(types).to include("form", "field")

      IrClimate::Learn.save_choice!(ac, modes: %w[frio], fans: %w[auto], temp_min: 18, temp_max: 19, transport_id: remote.id)
      screen("#{url}?passo=off")
      expect(types - known).to eq([])
      expect(types).not_to include("reload")

      submit("#{url}/codigo", [ [ "key", "off" ] ])
      expect(response).to have_http_status(:ok)
      expect(last_command).to have_attributes(command: "learn", value: "ar-ir:#{ac.id}:off")
      expect(types).to include("reload")
      expect(types - known).to eq([])

      transport.codes << tc(1)
      run_last_command
      screen("#{url}?passo=off")
      expect(types - known).to eq([])
      expect(response.body).to include("Código recebido.")
    end
  end

  describe "API" do
    it "combinação sem código dá 422 antes de criar o comando; a que tem código entra na fila" do
      ar = ac.points.index_by { |p| p.address["ir_ac"] }
      IrClimate::Learn.save_choice!(ac, modes: %w[frio], fans: %w[auto alta], temp_min: 22, temp_max: 23, transport_id: remote.id)
      [ [ "off", tc(1) ], [ "frio|auto|22", tc(22) ], [ "frio|auto|23", tc(23) ], [ "frio|alta|23", tc(123) ] ].each do |key, code|
        transport.codes << code
        ExecuteCommandJob.perform_now(IrClimate::Learn.learn!(ac.reload, key, user: nil).id)
      end
      ar["temp"].report!(22)

      expect do
        post "/api/v1/points/#{ar['wind'].id}/commands", params: { command: "select", value: "alta" }, headers: auth_headers(owner), as: :json
      end.not_to change(Command, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("code" => "no_ir_code", "message" => "Sem código para Refrigerar, Alta, 22 °C. Aprenda essa combinação no assistente ou escolha outra.")

      post "/api/v1/points/#{ar['temp'].id}/commands", params: { command: "set", value: 23 }, headers: auth_headers(owner), as: :json
      expect(response).to have_http_status(:accepted)

      get "/api/v1/devices/#{ac.id}/ir_climate", headers: auth_headers(owner)
      expect(response.parsed_body["data"]).to include("local" => true, "set_id" => "learned", "set_label" => "Aprendidos no controle (4 de 5)")
      expect(response.parsed_body.dig("data", "learn")).to include("learned" => 4, "total" => 5, "has_off" => true)
    end
  end
end
