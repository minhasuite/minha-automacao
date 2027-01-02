require "rails_helper"

# Minha Eva lendo a casa (minhasuite/issues#323): /api/v1/eva com a chave de integração `read` (contrato em
# minha-eva/docs/INTEGRACAO.md, seções 1, 3.1 e 3.2). Só leitura; portão, fechadura, sirene e alarme nunca saem.
RSpec.describe "API v1 · Minha Eva", type: :request do
  let(:tenant) { create(:tenant) }
  let!(:owner) { create(:user, tenant: tenant, role: "owner") }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let!(:outro) { within(tenant) { create(:site, name: "Loja") } }
  let!(:sala) { within(tenant) { create(:area, site: site, name: "Sala") } }
  let!(:device) { within(tenant) { create(:device, site: site, area: sala, name: "Quadro") } }
  let!(:luz) { within(tenant) { create(:point, device: device, name: "Luz do teto", key: "sala.luz", value: true) } }
  let!(:porta) { within(tenant) { create(:point, device: device, name: "Porta da frente", key: "sala.porta", capability: "contact", value: true) } }
  let!(:temp) do
    within(tenant) { create(:point, device: device, name: "Temperatura", key: "sala.temp", capability: "measure", unit: "°C", value: 24.5, device_class: "temperature") }
  end
  let!(:camera) do
    within(tenant) { create(:point, device: device, name: "Câmera 192.168.0.10", key: "sala.cam_mov", capability: "motion", value: false, quality: "unavailable") }
  end
  let!(:portao) do
    within(tenant) { create(:point, device: device, name: "Portão", key: "garagem.portao", capability: "gate", value: "open", options: %w[open closed], risk: "critical") }
  end
  let!(:fechadura) { within(tenant) { create(:point, device: device, name: "Fechadura", key: "sala.fechadura", capability: "contact", value: true, device_class: "lock") } }
  let!(:sirene) { within(tenant) { create(:point, device: device, name: "Sirene", key: "sala.sirene", value: true, risk: "critical") } }
  let(:plain) { within(tenant) { ServiceApiKey.issue(owner, name: "Minha Eva", scopes: %w[read], site_ids: [ site.id ]) }.last }
  let(:headers) { { "X-Api-Key" => plain, "Content-Type" => "application/json" } }

  def chamar(nome, corpo = {}, h = headers)
    post "/api/v1/eva/ferramentas/#{nome}", params: { conta_id: tenant.eva_instalacao_id, empresa_id: site.id.to_s }.merge(corpo).to_json, headers: h
  end

  describe "chave que não serve às ferramentas" do
    it "chave sem read: 403" do
      _, sem_read = within(tenant) { ServiceApiKey.issue(owner, name: "Só comando", scopes: %w[command], site_ids: [ site.id ]) }
      get "/api/v1/eva/ferramentas", headers: { "X-Api-Key" => sem_read }
      expect(response).to have_http_status(:forbidden)
    end

    it "Bearer do app: 403" do
      get "/api/v1/eva/ferramentas", headers: auth_headers(owner)
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/eva/ferramentas/resumo_do_local", params: { conta_id: owner.id, empresa_id: site.id }, headers: auth_headers(owner)
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("forbidden")
    end
  end

  describe "GET /eva/ferramentas" do
    it "lista as duas de leitura, sem nenhuma de escrita" do
      get "/api/v1/eva/ferramentas", headers: headers
      expect(response).to have_http_status(:ok)
      expect(data.pluck("nome")).to eq(%w[estado_dos_pontos resumo_do_local])
      expect(data.pluck("acesso").uniq).to eq([ "le" ])
      expect(data.pluck("papel").uniq).to eq([ "guest" ])
      expect(data.map { |f| f["nome"] }).to all(match(/\A[a-z][a-z0-9_]{2,48}\z/))
      params = data.first["parametros"]
      expect(params["type"]).to eq("object")
      expect(params["properties"].keys).to eq(%w[area tipo nome])
      expect(params["properties"].keys).not_to include("conta_id", "empresa_id")
    end
  end

  describe "POST /eva/ferramentas/:nome" do
    it "estado_dos_pontos: nome, área, valor, qualidade e quando mudou, com o sensível oculto e sem portão crítico" do
      chamar("estado_dos_pontos")
      expect(response).to have_http_status(:ok)
      res = data["resultado"]
      nomes = res["pontos"].pluck("nome")
      expect(nomes.join).to include("Luz do teto", "Porta da frente", "Temperatura")
      expect(nomes.join).not_to include("Portão", "Fechadura", "Sirene")
      t = res["pontos"].find { |p| p["nome"].include?("Temperatura") }
      expect(t).to include("area" => "Sala", "unidade" => "°C", "qualidade" => "ok")
      expect(t["valor"]).to include("24,5")
      cam = res["pontos"].find { |p| p["qualidade"] == "sem sinal" }
      expect(cam["nome"]).to include("oculto")
      expect(response.body).not_to include("192.168.0.10", "sala.temp", "garagem.portao", "virtual")
      expect(data["link"]).to be_nil # sem APP_HOST nem acesso remoto
    end

    it "estado_dos_pontos filtra por tipo, área e nome, e o link https vai ao ponto" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("APP_HOST").and_return("casa.exemplo.com")
      chamar("estado_dos_pontos", argumentos: { tipo: "temperatura", area: "Sala" })
      expect(data["resultado"]["pontos"].size).to eq(1)
      expect(data["link"]).to eq("https://casa.exemplo.com/pontos/#{temp.id}")
      chamar("estado_dos_pontos", argumentos: { tipo: "porta" })
      expect(data["resultado"]["pontos"].pluck("nome").join).to include("Porta da frente")
      expect(data["resultado"]["pontos"].pluck("nome").join).not_to include("Fechadura")
      chamar("estado_dos_pontos", argumentos: { tipo: "luz" })
      expect(data["resultado"]["pontos"].pluck("nome").join).to include("Luz do teto")
      chamar("estado_dos_pontos", argumentos: { tipo: "movimento" })
      expect(data["resultado"]["total"]).to eq(1)
      chamar("estado_dos_pontos", argumentos: { tipo: "umidade" })
      expect(data["resultado"]["total"]).to eq(0)
      chamar("estado_dos_pontos", argumentos: { nome: "portão" })
      expect(data["resultado"]["total"]).to eq(0)
      expect(data["link"]).to eq("https://casa.exemplo.com/locais/#{site.id}")
    end

    it "resumo_do_local: luzes, portas abertas, sem sinal e temperatura por área; nunca portão, fechadura ou sirene" do
      chamar("resumo_do_local")
      expect(response).to have_http_status(:ok)
      res = data["resultado"]
      expect(res["luzes_acesas"].join).to include("Luz do teto")
      expect(res["portas_e_janelas_abertas"].join).to include("Porta da frente")
      expect(res["portas_e_janelas_abertas"].join).not_to include("Fechadura")
      expect(res["aparelhos_sem_sinal"]).to eq([ "Quadro" ])
      expect(res["temperatura_por_area"]).to eq([ { "area" => "Sala", "valor" => "24,5 °C" } ])
      expect(response.body).not_to include("Portão", "Sirene", "Fechadura")
    end

    it "painel de alarme e switch_as_x mostrado como fechadura ficam fora, mesmo sem risco crítico" do
      within(tenant) do
        create(:point, device: device, name: "Painel do alarme", key: "sala.alarme", capability: "enum", value: "armed_away",
                       options: %w[disarmed armed_away], helper: "alarm_panel")
        create(:point, device: device, name: "Tranca do portãozinho", key: "sala.tranca", value: true,
                       helper: "switch_as_x", address: { "source" => luz.id, "kind" => "lock" })
        create(:point, device: device, name: "Abajur", key: "sala.abajur", value: true,
                       helper: "switch_as_x", address: { "source" => luz.id, "kind" => "light" })
      end
      chamar("estado_dos_pontos")
      nomes = data["resultado"]["pontos"].pluck("nome").join
      expect(nomes).to include("Abajur")
      expect(nomes).not_to include("Painel do alarme", "Tranca do portãozinho")
      chamar("resumo_do_local")
      expect(response.body).not_to include("Painel do alarme", "Tranca do portãozinho")
    end

    it "só lê: nada de comando, auditoria ou pedido de IA" do
      chamar("resumo_do_local") # primeiro uso da chave (o vigia aprende a rede)
      expect do
        chamar("estado_dos_pontos")
        chamar("resumo_do_local")
      end.not_to(change { ActsAsTenant.without_tenant { [ Command.count, AuditEvent.count, AiCall.count ] } })
    end

    it "local fora da chave: 403 sem dado do local" do
      post "/api/v1/eva/ferramentas/resumo_do_local", params: { conta_id: tenant.eva_instalacao_id, empresa_id: outro.id.to_s }.to_json, headers: headers
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("forbidden")
      expect(response.body).not_to include("Loja", outro.id.to_s)
      post "/api/v1/eva/ferramentas/resumo_do_local", params: { conta_id: tenant.eva_instalacao_id, empresa_id: "nao-existe" }.to_json, headers: headers
      expect(response).to have_http_status(:forbidden)
    end

    it "local da chave sem papel do dono da chave: 403" do
      membro = create(:user, tenant: tenant, role: "member")
      _, chave = within(tenant) { ServiceApiKey.issue(membro, name: "Eva", scopes: %w[read], site_ids: [ site.id ]) }
      post "/api/v1/eva/ferramentas/resumo_do_local", params: { conta_id: tenant.eva_instalacao_id, empresa_id: site.id.to_s }.to_json,
                                                      headers: { "X-Api-Key" => chave, "Content-Type" => "application/json" }
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("Casa")
    end

    it "conta_id que não é o desta instalação (o id do dono, outra instalação): 403" do
      chamar("resumo_do_local", conta_id: owner.id.to_s)
      expect(response).to have_http_status(:forbidden)
      chamar("resumo_do_local", conta_id: "ma-#{SecureRandom.uuid}")
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("forbidden")
    end

    it "ferramenta inexistente: 404" do
      chamar("apagar_luzes")
      expect(response).to have_http_status(:not_found)
      expect(json.dig("error", "code")).to eq("not_found")
    end

    it "argumento fora do schema: 422 validation_failed" do
      [ { tipo: "fechadura" }, { extra: "x" }, { area: 3 }, { nome: "x" * 101 } ].each do |args|
        chamar("estado_dos_pontos", argumentos: args)
        expect(response).to have_http_status(:unprocessable_content), args.inspect
        expect(json.dig("error", "code")).to eq("validation_failed")
      end
      chamar("resumo_do_local", argumentos: "texto")
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "o link usa o endereço https do acesso remoto ligado" do
      tenant.update!(settings: tenant.settings.to_h.merge("remote_access" => { "enabled" => true, "url" => "https://ma-casa.exemplo.com/" }))
      chamar("resumo_do_local")
      expect(data["link"]).to eq("https://ma-casa.exemplo.com/locais/#{site.id}")
    end

    it "acesso remoto desligado não vira link, e o APP_HOST com https:// não dobra o esquema" do
      tenant.update!(settings: tenant.settings.to_h.merge("remote_access" => { "enabled" => false, "url" => "https://ma-casa.exemplo.com" }))
      chamar("resumo_do_local")
      expect(data["link"]).to be_nil
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("APP_HOST").and_return("https://casa.exemplo.com/")
      chamar("resumo_do_local")
      expect(data["link"]).to eq("https://casa.exemplo.com/locais/#{site.id}")
    end

    it "APP_HOST que é IP (v4 ou v6) ou localhost não vira link: não abre de fora da casa" do
      allow(ENV).to receive(:[]).and_call_original
      [ "192.168.0.5:3000", "[fd00::5]:3000", "https://[::1]/", "localhost" ].each do |host|
        allow(ENV).to receive(:[]).with("APP_HOST").and_return(host)
        chamar("resumo_do_local")
        expect(data["link"]).to be_nil, host
      end
    end
  end
end
