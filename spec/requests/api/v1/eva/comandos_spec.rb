require "rails_helper"

# Minha Eva comandando a casa com cartão de aprovação (minhasuite/issues#330; contrato em minha-eva/docs/INTEGRACAO.md,
# seção 3.3). A ferramenta de escrita só cria o EvaItem e devolve o cartão; o comando sai no /confirmar, pelo
# Points::Command (ou Scene#activate!) com o dono da chave como autor e a origem "eva".
RSpec.describe "API v1 · Minha Eva · comandos", type: :request do
  let(:tenant) { create(:tenant) }
  let!(:owner) { create(:user, tenant: tenant, role: "owner", name: "Ana Dona") }
  let!(:site) { within(tenant) { create(:site, name: "Loja Centro") } }
  let!(:outro) { within(tenant) { create(:site, name: "Casa") } }
  let!(:salao) { within(tenant) { create(:area, site: site, name: "Salão") } }
  let!(:quadro) { within(tenant) { create(:device, site: site, area: salao, name: "Quadro") } }
  let!(:luz) { within(tenant) { create(:point, device: quadro, name: "Luz do salão", key: "salao.luz", value: true, writable: true, device_class: "light") } }
  let!(:luz2) { within(tenant) { create(:point, device: quadro, name: "Luz da vitrine", key: "salao.vitrine", value: true, writable: true, device_class: "light") } }
  let!(:dimmer) do
    within(tenant) do
      create(:point, device: quadro, name: "Brilho do balcão", key: "salao.brilho", capability: "dimmer", value: 20, writable: true,
                     min: 0, max: 100, unit: "%", data_type: "integer")
    end
  end
  let(:escopos) { %w[read command] }
  let(:chave_e_plain) { within(tenant) { ServiceApiKey.issue(owner, name: "Minha Eva (perguntas)", scopes: escopos, site_ids: [ site.id ]) } }
  let(:plain) { chave_e_plain.last }
  let(:headers) { { "X-Api-Key" => plain, "Content-Type" => "application/json" } }
  let(:conta) { { conta_id: tenant.eva_instalacao_id, empresa_id: site.id.to_s } }

  def pedir(nome, argumentos, h = headers, idem: nil)
    h = h.merge("Idempotency-Key" => idem) if idem
    post "/api/v1/eva/ferramentas/#{nome}", params: conta.merge(argumentos: argumentos).to_json, headers: h
  end

  def item_de(resposta = data) = ActsAsTenant.without_tenant { EvaItem.find(resposta["item_id"]) }
  def confirmar(id, versao, corpo = {}) = post("/api/v1/eva/itens/#{id}/confirmar", params: conta.merge(versao: versao).merge(corpo).to_json, headers: headers)
  def comandos = ActsAsTenant.without_tenant { Command.count }
  def itens = ActsAsTenant.without_tenant { EvaItem.count }

  describe "GET /eva/ferramentas" do
    it "com read + command lista as duas de escrita; só com read, a lista de hoje" do
      get "/api/v1/eva/ferramentas", headers: headers
      expect(data.pluck("nome")).to eq(%w[estado_dos_pontos resumo_do_local comandar_ponto acionar_cena])
      escrita = data.select { |f| f["acesso"] == "escreve" }
      expect(escrita.pluck("papel").uniq).to eq([ "guest" ])
      expect(escrita.first.dig("parametros", "properties", "acao", "enum")).to eq(%w[ligar desligar alternar ajustar])

      _, so_leitura = within(tenant) { ServiceApiKey.issue(owner, name: "Eva", scopes: %w[read], site_ids: [ site.id ]) }
      get "/api/v1/eva/ferramentas", headers: { "X-Api-Key" => so_leitura }
      expect(data.pluck("nome")).to eq(%w[estado_dos_pontos resumo_do_local])
    end
  end

  describe "POST /eva/ferramentas/<escrita>" do
    it "chave sem command: 403 sem item" do
      _, so_leitura = within(tenant) { ServiceApiKey.issue(owner, name: "Eva", scopes: %w[read], site_ids: [ site.id ]) }
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, { "X-Api-Key" => so_leitura, "Content-Type" => "application/json" })
      expect(response).to have_http_status(:forbidden)
      expect(json["error"]).to include("code" => "forbidden", "message" => "A chave não tem permissão de comando.")
      expect(itens).to eq(0)
    end

    it "cria só o item, sem nenhum Command, e devolve o cartão do contrato" do
      freeze_time do
        expect { pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }) }.not_to(change { comandos })
        expect(response).to have_http_status(:ok)
        expect(data).to include("pendente" => true, "resumo" => "Desligar Luz do salão — Loja Centro")
        cartao = data["cartao"]
        expect(cartao.keys).to match_array(%w[item_id titulo porque campos expira_em editar_url versao])
        expect(cartao).to include("item_id" => data["item_id"], "titulo" => "Desligar Luz do salão — Loja Centro", "porque" => nil,
                                  "editar_url" => nil, "expira_em" => 10.minutes.from_now.iso8601)
        expect(cartao["versao"]).to match(/\A\h{64}\z/)
        expect(cartao["campos"].size).to eq(1)
        campo = cartao["campos"].first
        expect(campo["rotulo"]).to eq("Luz do salão · Salão")
        expect(campo["antes"]).not_to eq(campo["depois"])
        item = item_de
        expect(item).to have_attributes(estado: "pendente", kind: "ponto", user_id: owner.id, site_id: site.id, service_api_key_id: chave_e_plain.first.id)
        expect(item.payload).to eq("ponto_ids" => [ luz.id ], "comando" => "off", "valor" => nil)
        expect(luz.reload.value).to be(true)
      end
    end

    it "a mesma Idempotency-Key da mesma chave devolve o mesmo item (200), em qualquer estado" do
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "eva-abc")
      primeiro = data["item_id"]
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "eva-abc")
      expect(response).to have_http_status(:ok)
      expect(data["item_id"]).to eq(primeiro)
      ActsAsTenant.without_tenant { EvaItem.find(primeiro).update!(estado: "cancelado") }
      pedir("comandar_ponto", { nome: "Luz da vitrine", acao: "ligar" }, idem: "eva-abc")
      expect(data["item_id"]).to eq(primeiro)
      expect(itens).to eq(1)
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "eva-outra")
      expect(data["item_id"]).not_to eq(primeiro)
    end

    it "teto: 10 pendentes no local; o 11º é 422 too_many_pending sem item" do
      10.times { |i| pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "k#{i}") }
      expect(itens).to eq(10)
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "k10")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "code")).to eq("too_many_pending")
      expect(itens).to eq(10)
      travel 11.minutes do # os vencidos não contam
        pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "k11")
        expect(response).to have_http_status(:ok)
      end
    end

    it "só a área: desligar pega as luzes da área num cartão, e as bloqueadas somem caladas" do
      within(tenant) { create(:point, device: quadro, name: "Luz da sirene", key: "salao.sirene", value: true, writable: true, device_class: "siren") }
      pedir("comandar_ponto", { area: "Salão", acao: "desligar" })
      expect(response).to have_http_status(:ok)
      expect(data["resumo"]).to eq("Desligar 2 luzes de Salão — Loja Centro")
      expect(data["cartao"]["campos"].pluck("rotulo").join).to include("Luz do salão", "Luz da vitrine")
      expect(response.body).not_to include("sirene")
      expect(item_de.payload["ponto_ids"]).to contain_exactly(luz.id, luz2.id)
    end

    it "nome que casa com mais de um ponto: 422 com até 5 nomes para escolher" do
      pedir("comandar_ponto", { nome: "Luz", acao: "ligar" })
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "code")).to eq("validation_failed")
      expect(json.dig("error", "opcoes")).to contain_exactly("Luz do salão", "Luz da vitrine")
      pedir("comandar_ponto", { nome: "Geladeira", acao: "ligar" })
      expect(response).to have_http_status(:unprocessable_content)
      expect(itens).to eq(0)
    end

    it "ajustar valida o valor pelo próprio Points::Command e mostra o pedido no título" do
      pedir("comandar_ponto", { nome: "Brilho do balcão", acao: "ajustar", valor: "150" })
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "message")).to include("fora da faixa")
      pedir("comandar_ponto", { nome: "Brilho do balcão", acao: "ajustar", valor: "50" })
      expect(response).to have_http_status(:ok)
      expect(data["resumo"]).to start_with("Ajustar Brilho do balcão para 50")
      expect(item_de.payload).to include("comando" => "set", "valor" => 50)
    end

    describe "o que nunca vira cartão: 422 'Isso só pelo Minha Automação.' sem item" do
      def expect_recusa(nome, argumentos)
        pedir(nome, argumentos)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json["error"]).to include("code" => "validation_failed", "message" => "Isso só pelo Minha Automação.")
        expect(itens).to eq(0)
      end

      it "portão (capacidade gate)" do
        within(tenant) { create(:point, device: quadro, name: "Portão", key: "g.portao", capability: "gate", value: "closed", options: %w[open closed], writable: true) }
        expect_recusa("comandar_ponto", { nome: "Portão", acao: "ligar" })
      end

      it "fechadura (classe lock) e sirene (classe siren)" do
        within(tenant) do
          create(:point, device: quadro, name: "Fechadura", key: "g.fech", value: true, writable: true, device_class: "lock")
          create(:point, device: quadro, name: "Sirene", key: "g.sirene", value: false, writable: true, device_class: "siren")
        end
        expect_recusa("comandar_ponto", { nome: "Fechadura", acao: "desligar" })
        expect_recusa("comandar_ponto", { nome: "Sirene", acao: "ligar" })
      end

      it "painel de alarme" do
        within(tenant) do
          create(:point, device: quadro, name: "Alarme", key: "g.alarme", capability: "enum", value: "disarmed", options: %w[disarmed armed_away],
                         helper: "alarm_panel", writable: true)
        end
        expect_recusa("comandar_ponto", { nome: "Alarme", acao: "ligar" })
      end

      it "ponto sensível e ponto crítico" do
        within(tenant) do
          create(:point, device: quadro, name: "Bomba", key: "g.bomba", value: false, writable: true, risk: "sensitive")
          create(:point, device: quadro, name: "Disjuntor", key: "g.disj", value: true, writable: true, risk: "critical")
        end
        expect_recusa("comandar_ponto", { nome: "Bomba", acao: "ligar" })
        expect_recusa("comandar_ponto", { nome: "Disjuntor", acao: "desligar" })
      end

      it "cena que toca o portão" do
        within(tenant) do
          portao = create(:point, device: quadro, name: "Portão", key: "g.portao", capability: "gate", value: "closed", options: %w[open closed], writable: true)
          site.scenes.create!(name: "Saída", items: [ { "point_id" => luz.id, "command" => "off" }, { "point_id" => portao.id, "command" => "pulse" } ])
        end
        expect_recusa("acionar_cena", { nome: "Saída" })
      end

      it "ponto de automação e ponto de script" do
        within(tenant) do
          autos = create(:device, site: site, area: salao, name: "Automações", external_id: AutomationPoints::DEVICE_ID)
          create(:point, device: autos, name: "Luz automática", key: "a.luz", value: true, writable: true, address: { "automation_id" => SecureRandom.uuid })
          scripts = create(:device, site: site, area: salao, name: "Scripts", external_id: Scripts::DEVICE_ID)
          create(:point, device: scripts, name: "Rotina da noite", key: "s.noite", capability: "script", writable: true)
        end
        expect_recusa("comandar_ponto", { nome: "Luz automática", acao: "desligar" })
        expect_recusa("comandar_ponto", { nome: "Rotina da noite", acao: "ligar" })
      end

      it "área só com luzes bloqueadas: a mesma recusa" do
        within(tenant) do
          cozinha = create(:area, site: site, name: "Cozinha")
          dev = create(:device, site: site, area: cozinha, name: "Painel")
          create(:point, device: dev, name: "Luz sensível", key: "c.luz", value: true, writable: true, device_class: "light", risk: "sensitive")
        end
        expect_recusa("comandar_ponto", { area: "Cozinha", acao: "desligar" })
      end
    end
  end

  describe "rotas do item" do
    before { pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }) }

    let(:cartao) { data["cartao"] }

    it "confirmar comanda pelo Points::Command com o dono da chave e a origem eva, e responde 'Enviado'" do
      id = cartao["item_id"]
      confirmar(id, cartao["versao"])
      expect(response).to have_http_status(:ok)
      expect(data).to include("item_id" => id, "estado" => "confirmado", "mensagem" => "Enviado: Desligar Luz do salão.")
      cmd = ActsAsTenant.without_tenant { Command.find(data["criado_id"]) }
      expect(cmd).to have_attributes(point_id: luz.id, command: "off", source: "eva", user_id: owner.id)
      expect(item_de("item_id" => id)).to have_attributes(estado: "confirmado", command_ids: [ cmd.id ])
      expect(luz.reload.value).to be(false)
      why = within(tenant) { Points::Why.call(luz.reload) }
      expect(why.first.label).to eq("Pela Minha Eva, por Ana Dona")
      expect(Command::SOURCES["eva"]).to eq("Minha Eva")
    end

    it "dois confirmar comandam uma vez só: o segundo é 409 ja_resolvido com o estado" do
      confirmar(cartao["item_id"], cartao["versao"])
      expect { confirmar(cartao["item_id"], cartao["versao"]) }.not_to(change { comandos })
      expect(response).to have_http_status(:conflict)
      expect(json["error"]).to include("code" => "ja_resolvido", "estado" => "confirmado")
    end

    it "passou do expira_em: 410 item_expirado e o item fica vencido" do
      travel 11.minutes do
        confirmar(cartao["item_id"], cartao["versao"])
        expect(response).to have_http_status(:gone)
        expect(json.dig("error", "code")).to eq("item_expirado")
      end
      expect(item_de(cartao).estado).to eq("vencido")
      expect(comandos).to eq(0)
    end

    it "ponto apagado: 410 item_expirado" do
      within(tenant) { luz.destroy! }
      confirmar(cartao["item_id"], cartao["versao"])
      expect(response).to have_http_status(:gone)
      expect(json.dig("error", "code")).to eq("item_expirado")
    end

    it "versão diferente ou cadastro que mudou: 409 dado_mudou, sem cartão novo; o valor mudar não conta" do
      within(tenant) { luz.update!(value: false) } # leitura nova: a versão não muda
      confirmar(cartao["item_id"], "outra")
      expect(response).to have_http_status(:conflict)
      expect(json["error"]).to include("code" => "dado_mudou")
      expect(json["error"]).not_to have_key("cartao")

      pedir("comandar_ponto", { nome: "Luz da vitrine", acao: "desligar" })
      novo = data["cartao"]
      within(tenant) { luz2.update!(name: "Luz da vitrine nova") }
      confirmar(novo["item_id"], novo["versao"])
      expect(json.dig("error", "code")).to eq("dado_mudou")
      expect(comandos).to eq(0)
    end

    it "ponto que virou bloqueado: 410 item_expirado com 'Isso só pelo Minha Automação.'" do
      within(tenant) { luz.update!(risk: "critical") }
      confirmar(cartao["item_id"], cartao["versao"])
      expect(response).to have_http_status(:gone)
      expect(json["error"]).to include("code" => "item_expirado", "message" => "Isso só pelo Minha Automação.")
      expect(comandos).to eq(0)
    end

    it "dono da chave sem papel para comandar (Leitor): 403 sem_permissao, ao pedir e ao confirmar" do
      membro = create(:user, tenant: tenant, role: "member")
      within(tenant) do
        create(:site_membership, site: outro, user: membro, role: "technician") # fora do modo cliente (que não vê /api/v1/eva)
        create(:site_membership, site: site, user: membro, role: "guest")
      end
      _, chave = within(tenant) { ServiceApiKey.issue(membro, name: "Eva", scopes: %w[read command], site_ids: [ site.id ]) }
      h = { "X-Api-Key" => chave, "Content-Type" => "application/json" }
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, h)
      expect(response).to have_http_status(:ok)
      c = data["cartao"]
      within(tenant) { SiteMembership.find_by!(user: membro, site: site).update!(role: "viewer") }
      post "/api/v1/eva/itens/#{c['item_id']}/confirmar", params: conta.merge(versao: c["versao"]).to_json, headers: h
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("sem_permissao")
      pedir("comandar_ponto", { nome: "Luz da vitrine", acao: "desligar" }, h)
      expect(response).to have_http_status(:forbidden)
      expect(json.dig("error", "code")).to eq("sem_permissao")
      expect(comandos).to eq(0)
    end

    it "aparelho sem sinal ou local em sombra: 422 execucao_falhou, item falhou e nada enviado" do
      within(tenant) { luz.update!(quality: "unavailable") }
      confirmar(cartao["item_id"], cartao["versao"])
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "code")).to eq("execucao_falhou")
      expect(item_de(cartao).estado).to eq("falhou")

      pedir("comandar_ponto", { nome: "Luz da vitrine", acao: "desligar" })
      novo = data["cartao"]
      within(tenant) { site.update!(shadow: true) }
      confirmar(novo["item_id"], novo["versao"])
      expect(json.dig("error", "code")).to eq("execucao_falhou")
      expect(comandos).to eq(0)
    end

    it "recusar fecha cancelado sem comandar; consultar diz o estado" do
      post "/api/v1/eva/itens/#{cartao['item_id']}/recusar", params: conta.merge(versao: cartao["versao"], motivo: "editado").to_json, headers: headers
      expect(response).to have_http_status(:ok)
      expect(data).to include("estado" => "cancelado")
      expect(item_de(cartao)).to have_attributes(estado: "cancelado", motivo: "editado")
      get "/api/v1/eva/itens/#{cartao['item_id']}", params: conta, headers: headers
      expect(data).to include("item_id" => cartao["item_id"], "estado" => "cancelado")
      expect(comandos).to eq(0)
    end

    it "consultar um pendente vencido já diz vencido" do
      travel 11.minutes do
        get "/api/v1/eva/itens/#{cartao['item_id']}", params: conta, headers: headers
        expect(data["estado"]).to eq("vencido")
      end
    end

    it "outra conta, outro local, outra chave ou chave sem command: 404 nao_encontrado (ou 403 sem command)" do
      id = cartao["item_id"]
      post "/api/v1/eva/itens/#{id}/confirmar", params: conta.merge(conta_id: owner.id.to_s, versao: cartao["versao"]).to_json, headers: headers
      expect(response).to have_http_status(:not_found)
      expect(json.dig("error", "code")).to eq("nao_encontrado")
      post "/api/v1/eva/itens/#{id}/confirmar", params: conta.merge(empresa_id: outro.id.to_s, versao: cartao["versao"]).to_json, headers: headers
      expect(response).to have_http_status(:not_found)
      _, outra = within(tenant) { ServiceApiKey.issue(owner, name: "Outra", scopes: %w[read command], site_ids: [ site.id ]) }
      post "/api/v1/eva/itens/#{id}/confirmar", params: conta.merge(versao: cartao["versao"]).to_json,
                                                 headers: { "X-Api-Key" => outra, "Content-Type" => "application/json" }
      expect(response).to have_http_status(:not_found)
      _, leitura = within(tenant) { ServiceApiKey.issue(owner, name: "Leitura", scopes: %w[read], site_ids: [ site.id ]) }
      get "/api/v1/eva/itens/#{id}", params: conta, headers: { "X-Api-Key" => leitura }
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/eva/itens/#{id}", params: conta, headers: auth_headers(owner)
      expect(response).to have_http_status(:forbidden)
      expect(comandos).to eq(0)
    end
  end

  it "acionar_cena: cartão com o nome do local e, confirmado, a cena é acionada com a origem eva" do
    within(tenant) { site.scenes.create!(name: "Boa noite", items: [ { "point_id" => luz.id, "command" => "off" }, { "point_id" => luz2.id, "command" => "off" } ]) }
    pedir("acionar_cena", { nome: "boa noite" })
    expect(response).to have_http_status(:ok)
    expect(data["resumo"]).to eq("Acionar cena Boa noite — Loja Centro")
    expect(comandos).to eq(0)
    confirmar(data["item_id"], data["cartao"]["versao"])
    expect(response).to have_http_status(:ok)
    expect(data["mensagem"]).to eq("Enviado: Acionar cena Boa noite.")
    criados = ActsAsTenant.without_tenant { Command.order(:created_at).to_a }
    expect(criados.map(&:source).uniq).to eq([ "eva" ])
    expect(criados.map(&:user_id).uniq).to eq([ owner.id ])
    expect(criados.map(&:point_id)).to contain_exactly(luz.id, luz2.id)
  end

  it "acionar_cena: ponto da cena desativado depois do cartão dá 422 execucao_falhou sem enviar nada" do
    within(tenant) { site.scenes.create!(name: "Boa noite", items: [ { "point_id" => luz.id, "command" => "off" }, { "point_id" => luz2.id, "command" => "off" } ]) }
    pedir("acionar_cena", { nome: "boa noite" })
    within(tenant) { luz2.update!(disabled: true) }
    confirmar(data["item_id"], data["cartao"]["versao"])
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "code")).to eq("execucao_falhou")
    expect(comandos).to eq(0)
    expect(ActsAsTenant.without_tenant { EvaItem.last.estado }).to eq("falhou")
  end

  it "o log do pedido não tem o nome do ponto, a área, o título nem a versão" do
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    anterior = [ Rails.logger, ActionController::Base.logger ]
    Rails.logger = ActionController::Base.logger = logger
    begin
      pedir("comandar_ponto", { nome: "Luz do salão", area: "Salão", acao: "desligar" })
      c = data["cartao"]
      confirmar(c["item_id"], c["versao"])
      expect(response).to have_http_status(:ok)
      expect(io.string).to include("/api/v1/eva")
      expect(io.string).not_to include("Luz do salão", "Salão", "Desligar", c["versao"])
    ensure
      Rails.logger, ActionController::Base.logger = anterior
    end
  end

  describe "Zerar, Exportar e a poda" do
    it "o EvaItem entra no Zerar (antes do local) e no Exportar" do
      expect(Accounts::WipeData::MODELS.index(EvaItem)).to be < Accounts::WipeData::MODELS.index(Site)
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" })
      export = Accounts::ExportData.call(tenant, owner)
      expect(export[:eva_items].size).to eq(1)
      Accounts::WipeData.call(tenant)
      expect(itens).to eq(0)
    end

    it "a poda diária vence o pendente vencido e apaga o resolvido há mais de 30 dias" do
      pedir("comandar_ponto", { nome: "Luz do salão", acao: "desligar" }, idem: "a")
      velho = item_de
      pedir("comandar_ponto", { nome: "Luz da vitrine", acao: "desligar" }, idem: "b")
      novo = item_de
      travel 11.minutes do
        EvaItem.podar!
        expect(ActsAsTenant.without_tenant { novo.reload.estado }).to eq("vencido")
      end
      ActsAsTenant.without_tenant { velho.update!(estado: "cancelado", resolvido_em: 31.days.ago) }
      ReadingsMaintenanceJob.perform_now
      ids = ActsAsTenant.without_tenant { EvaItem.pluck(:id) }
      expect(ids).to eq([ novo.id ])
    end
  end
end
