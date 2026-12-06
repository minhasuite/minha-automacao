require "rails_helper"

# Revisão de segurança, parte 2 (docs/seguranca.md): papéis por local × risco, API /api/v1, chaves de
# serviço e pessoas/convites, no ambiente de lib/seguranca/ambiente.rb. Cada `describe` é um item do
# checklist (P1…P7 = 2.1…2.7); o /cable está em spec/channels/seguranca_cable_spec.rb.
RSpec.describe "Segurança: papéis, API e chaves" do
  let!(:amb) { Seguranca::Ambiente.criar!(out: StringIO.new) }
  let(:tenant) { dono.tenant }
  let(:dono) { amb[:pessoas][:dono] }
  let(:admin) { amb[:pessoas][:admin] }
  let(:membro) { amb[:pessoas][:membro] } # resident na Casa, guest na Loja
  let(:convidado) { amb[:pessoas][:convidado] } # guest na Casa, operator na Loja
  let(:casa) { amb[:locais].fetch("Casa Seg") }
  let(:loja) { amb[:locais].fetch("Loja Seg") }
  let(:luz) { amb[:pontos][0] }
  let(:fechadura) { amb[:pontos][1] }
  let(:portao) { amb[:pontos][2] }
  let(:pessoas) { {} }

  # issues#126: estes casos conferem o papel NO local; com técnico noutro local a pessoa fica no modo completo
  # (o fechamento do modo cliente está em spec/requests/modo_cliente_spec.rb).
  def modo_completo_todos! = [ membro, convidado ].each { |u| modo_completo!(u) }

  # Pessoa "member" da instalação com `papel` na Casa (nil = sem papel em local nenhum).
  def na_casa(papel)
    pessoas[papel] ||= create(:user, tenant: tenant, role: "member", email: "seg.#{papel || 'sem'}@teste.com").tap do |u|
      within(tenant) { create(:site_membership, site: casa, user: u, role: papel) } if papel
    end.tap { |u| modo_completo!(u) if papel }
  end

  def api(verb, path, user, **params) = send(verb, path, params: params, headers: auth_headers(user), as: :json)
  def sign_in(user) = post("/entrar", params: { email: user.email, password: Seguranca::Ambiente::SENHA })
  def commands = within(tenant) { Command.count }

  def expect_web_forbidden(message = I18n.t("notices.forbidden"))
    expect(response).to have_http_status(:redirect)
    expect(flash[:alert]).to eq(message)
  end

  describe "P1 papel por local (2.1)" do
    it "API: sem papel = 404, papel baixo = 403, na ordem viewer < guest < … < technician < owner" do
      device = within(tenant) { create(:device, site: casa, name: "Quadro") }
      esperado = { # papel → [ver local, ver automações (sem leitor), cadastrar área, ver membros]
        nil => [ 404, 404, 404, 404 ],
        "viewer" => [ 200, 403, 403, 403 ],
        "guest" => [ 200, 200, 403, 403 ],
        "operator" => [ 200, 200, 403, 403 ],
        "resident" => [ 200, 200, 403, 403 ],
        "technician" => [ 200, 200, 201, 403 ],
        "owner" => [ 200, 200, 201, 200 ]
      }
      esperado.each do |papel, (ver, automacoes, cadastro, membros)|
        u = na_casa(papel)
        api(:get, "/api/v1/sites/#{casa.id}", u)
        expect(response.status).to eq(ver), "#{papel.inspect} ver o local"
        api(:get, "/api/v1/sites/#{casa.id}/automations", u)
        expect(response.status).to eq(automacoes), "#{papel.inspect} automações"
        api(:post, "/api/v1/sites/#{casa.id}/areas", u, name: "Área #{papel}")
        expect(response.status).to eq(cadastro), "#{papel.inspect} cadastro"
        api(:get, "/api/v1/sites/#{casa.id}/members", u)
        expect(response.status).to eq(membros), "#{papel.inspect} membros"
        api(:get, "/api/v1/devices/#{device.id}", u)
        expect(response.status).to eq(papel ? ([ "viewer" ].include?(papel) ? 403 : 200) : 404), "#{papel.inspect} dispositivo"
      end
    end

    it "web: sem papel = 404, papel baixo = recusado com o aviso (nada muda), leitor só nas telas de painel" do
      device = within(tenant) { create(:device, site: casa, name: "Quadro") }
      sign_in(na_casa(nil))
      get "/pontos/#{luz.id}"
      expect(response).to have_http_status(:not_found)
      get "/locais/#{casa.id}/editar"
      expect(response).to have_http_status(:not_found)

      sign_in(na_casa("viewer"))
      get "/pontos/#{luz.id}"
      expect(response).to have_http_status(:ok)
      get "/locais/#{casa.id}/regras"
      expect_web_forbidden(I18n.t("notices.viewer_only"))

      sign_in(na_casa("resident"))
      get "/dispositivos/#{device.id}/pontos/novo"
      expect_web_forbidden
      expect { post "/locais/#{casa.id}/areas", params: { area: { name: "Nova" } } }.not_to(change { within(tenant) { casa.areas.count } })
      expect_web_forbidden

      sign_in(na_casa("technician"))
      get "/dispositivos/#{device.id}/pontos/novo"
      expect(response).to have_http_status(:ok)
      get "/locais/#{casa.id}/editar"
      expect_web_forbidden

      sign_in(na_casa("owner"))
      get "/locais/#{casa.id}/editar"
      expect(response).to have_http_status(:ok)
    end

    it "dono e administrador da empresa são owner em todos os locais (Site#role_for); membro só onde tem papel" do
      within(tenant) do
        expect([ casa.role_for(dono), loja.role_for(admin) ]).to eq(%w[owner owner])
        expect([ casa.role_for(membro), loja.role_for(membro), casa.role_for(convidado), loja.role_for(convidado) ]).to eq(%w[resident guest guest operator])
      end
      api(:get, "/api/v1/sites/#{loja.id}/members", admin)
      expect(response).to have_http_status(:ok)
      api(:get, "/api/v1/sites", membro)
      expect(data.pluck("name")).to contain_exactly("Casa Seg", "Loja Seg")
    end
  end

  describe "P2 risco do ponto em todo caminho de comando (2.2)" do
    # papel → [normal, sensível, crítico]
    let(:matriz) do
      { "viewer" => [ false, false, false ], "guest" => [ true, false, false ], "operator" => [ true, true, false ],
        "resident" => [ true, true, true ], "technician" => [ true, true, true ], "owner" => [ true, true, true ] }
    end

    it "a regra: normal guest+, sensível operator+, crítico resident+" do
      matriz.each do |papel, pode|
        expect(%w[normal sensitive critical].map { |r| SiteMembership.allowed?(papel, :command, risk: r) }).to eq(pode), papel
      end
      expect(SiteMembership.allowed?("owner", :command, risk: "desconhecido")).to be(true)
      expect(SiteMembership.allowed?("technician", :command, risk: "desconhecido")).to be(false) # risco estranho = só owner
    end

    it "API (POST /points/:id/commands) e web (POST /pontos/:id/comando) seguem a matriz" do
      matriz.each do |papel, pode|
        u = na_casa(papel)
        [ luz, fechadura, portao ].zip(pode).each do |ponto, ok|
          antes = commands
          api(:post, "/api/v1/points/#{ponto.id}/commands", u, command: "on")
          expect(response.status).to eq(ok ? 202 : 403), "API #{papel} #{ponto.risk}"
          expect(commands - antes).to eq(ok ? 1 : 0)
        end
      end

      sign_in(na_casa("operator"))
      expect { post "/pontos/#{portao.id}/comando", params: { command: "on" } }.not_to(change { commands })
      expect_web_forbidden
      expect { post "/pontos/#{fechadura.id}/comando", params: { command: "on" } }.to change { commands }.by(1)
      sign_in(na_casa("guest"))
      expect { post "/pontos/#{fechadura.id}/comando", params: { command: "on" } }.not_to(change { commands })
      expect_web_forbidden
    end

    it "cena (API e web): o papel do ponto de maior risco" do
      cena = within(tenant) { casa.scenes.create!(name: "Sair", items: [ { "point_id" => luz.id, "command" => "off" }, { "point_id" => portao.id, "command" => "on" } ]) }
      api(:post, "/api/v1/scenes/#{cena.id}/activate", na_casa("operator"))
      expect(response).to have_http_status(:forbidden)
      api(:post, "/api/v1/scenes/#{cena.id}/activate", na_casa("resident"))
      expect(response).to have_http_status(:accepted)

      sign_in(na_casa("operator"))
      expect { post "/cenas/#{cena.id}/acionar" }.not_to(change { commands })
      expect_web_forbidden
    end

    it "script: o papel do risco de todos os pontos, inclusive os escolhidos nos campos" do
      fixo = within(tenant) { casa.scripts.create!(name: "Abrir").tap { |s| s.publish!({ "actions" => [ { "type" => "command", "point" => portao.id, "command" => "on" } ] }) } }
      api(:post, "/api/v1/scripts/#{fixo.id}/run", na_casa("operator"))
      expect(response).to have_http_status(:forbidden)
      api(:post, "/api/v1/scripts/#{fixo.id}/run", na_casa("resident"))
      expect(response).to have_http_status(:unprocessable_content) # crítico pede confirm_critical
      api(:post, "/api/v1/scripts/#{fixo.id}/run", na_casa("resident"), confirm_critical: true)
      expect(response).to have_http_status(:accepted)

      campo = within(tenant) do
        casa.scripts.create!(name: "Ligar", fields: [ { "name" => "alvo", "label" => "Alvo", "type" => "point", "required" => true } ])
            .tap { |s| s.publish!({ "actions" => [ { "type" => "command", "point" => "$alvo", "command" => "on" } ] }) }
      end
      api(:post, "/api/v1/scripts/#{campo.id}/run", na_casa("guest"), fields: { alvo: luz.id })
      expect(response).to have_http_status(:accepted)
      api(:post, "/api/v1/scripts/#{campo.id}/run", na_casa("guest"), fields: { alvo: fechadura.id })
      expect(response).to have_http_status(:forbidden)
    end

    it "automação roda sem usuário: quem publica precisa do cadastro (technician+, acima do crítico) e do papel do risco" do
      expect(SiteMembership::ROLES.index(SiteMembership::MIN_ROLE[:manage])).to be >= SiteMembership::ROLES.index(SiteMembership::MIN_ROLE_BY_RISK["critical"])
      auto = within(tenant) do
        casa.automations.create!(name: "Abre sozinho", draft: { "triggers" => [ { "type" => "state", "point" => luz.id, "to" => true } ],
                                                                "actions" => [ { "type" => "command", "point" => portao.id, "command" => "on" } ] })
      end
      api(:post, "/api/v1/automations/#{auto.id}/publish", na_casa("resident"))
      expect(response).to have_http_status(:forbidden)
      api(:post, "/api/v1/automations/#{auto.id}/publish", na_casa("technician"))
      expect(response).to have_http_status(:unprocessable_content) # crítico pede confirmação
      api(:post, "/api/v1/automations/#{auto.id}/publish", na_casa("technician"), confirm_critical: true)
      expect(response).to have_http_status(:ok)
    end

    it "lote do painel e voz: crítico nunca; o resto pelo papel" do
      papel = Struct.new(:role)
      expect([ luz, fechadura, portao ].map { |p| Assist.can_command?(papel.new("owner"), p) }).to eq([ true, true, false ])
      expect([ luz, fechadura, portao ].map { |p| Assist.can_command?(papel.new("guest"), p) }).to eq([ true, false, false ])
      expect([ luz, fechadura, portao ].map { |p| Dashboards::Batch.allowed?("operator", p) }).to eq([ true, true, false ])
      # O lote de ponta a ponta (crítico fora do lote, papel baixo pulado) está em spec/requests/experiencia_spec.rb.
    end
  end

  describe "P3 papel vencido (2.3)" do
    it "expires_at vencido: web e API respondem como sem papel (404)" do
      within(tenant) { SiteMembership.find_by!(site: casa, user: membro).update!(expires_at: 1.hour.from_now) }
      api(:get, "/api/v1/sites/#{casa.id}", membro)
      expect(response).to have_http_status(:ok)

      travel_to(2.hours.from_now) do
        api(:get, "/api/v1/sites/#{casa.id}", membro)
        expect(response).to have_http_status(:not_found)
        api(:post, "/api/v1/points/#{luz.id}/commands", membro, command: "on")
        expect(response).to have_http_status(:not_found)
        api(:get, "/api/v1/sites", membro)
        expect(data.pluck("name")).to eq([ "Loja Seg" ])

        sign_in(membro)
        get "/pontos/#{luz.id}"
        expect(response).to have_http_status(:not_found)
        expect { post "/pontos/#{luz.id}/comando", params: { command: "on" } }.not_to(change { commands })
      end
    end
  end

  describe "P4 API /api/v1: BOLA, BFLA, mass assignment e paginação (2.4)" do
    let(:outro) { within(tenant) { create(:site, name: "Outro Seg") } }
    let(:alheios) do # objetos de um local em que o membro não tem papel
      within(tenant) do
        area = create(:area, site: outro)
        device = create(:device, site: outro)
        point = create(:point, device: device)
        { site: outro, area: area, device: device, point: point,
          scene: outro.scenes.create!(name: "C", items: [ { "point_id" => point.id, "command" => "on" } ]),
          automation: outro.automations.create!(name: "A"), dashboard: Dashboard.create!(site: outro, name: "P", kind: "home", definition: { "schema_version" => 1, "views" => [ { "id" => "v", "title" => "V", "sections" => [ { "id" => "s", "widgets" => [] } ] } ] }) }
      end
    end

    def rotas(o) = [
      [ :get, "/api/v1/sites/#{o[:site].id}" ], [ :patch, "/api/v1/sites/#{o[:site].id}" ], [ :get, "/api/v1/sites/#{o[:site].id}/members" ],
      [ :get, "/api/v1/areas/#{o[:area].id}" ], [ :delete, "/api/v1/areas/#{o[:area].id}" ],
      [ :get, "/api/v1/devices/#{o[:device].id}" ], [ :patch, "/api/v1/devices/#{o[:device].id}" ],
      [ :get, "/api/v1/points/#{o[:point].id}" ], [ :patch, "/api/v1/points/#{o[:point].id}" ],
      [ :post, "/api/v1/points/#{o[:point].id}/commands" ], [ :get, "/api/v1/points/#{o[:point].id}/history" ],
      [ :get, "/api/v1/scenes/#{o[:scene].id}" ], [ :post, "/api/v1/scenes/#{o[:scene].id}/activate" ],
      [ :get, "/api/v1/automations/#{o[:automation].id}" ], [ :get, "/api/v1/dashboards/#{o[:dashboard].id}" ],
      [ :get, "/api/v1/sites/#{o[:site].id}/dashboards" ], [ :get, "/api/v1/sites/#{o[:site].id}/schedules" ]
    ]

    it "BOLA: id de outro local (sem papel) e de outra instalação = 404, sem mudar nada" do
      rotas(alheios).each do |verb, path|
        api(verb, path, membro, name: "Invadido", command: "on")
        expect(response.status).to eq(404), "#{verb} #{path}"
      end
      fora = create(:user, email: "fora@teste.com") # dono de outra instalação
      rotas(alheios).each do |verb, path|
        api(verb, path, fora, name: "Invadido", command: "on")
        expect(response.status).to eq(404), "outra instalação: #{verb} #{path}"
      end
      expect(within(tenant) { [ outro.reload.name, alheios[:point].reload.name, Command.where(point: alheios[:point]).count ] }).to eq([ "Outro Seg", alheios[:point].name, 0 ])
    end

    it "BFLA: membro e administrador nas rotas de dono/administrador = 403" do
      modo_completo_todos!
      { membro => [ [ :post, "/api/v1/sites" ], [ :get, "/api/v1/health_checks" ], [ :patch, "/api/v1/company" ], [ :post, "/api/v1/company/invites" ],
                    [ :get, "/api/v1/api_keys" ], [ :get, "/api/v1/system/queue" ] ],
        admin => [ [ :patch, "/api/v1/company" ], [ :post, "/api/v1/company/invites" ], [ :get, "/api/v1/api_keys" ], [ :post, "/api/v1/api_keys" ] ] }.each do |u, lista|
        lista.each do |verb, path|
          api(verb, path, u, name: "X")
          expect(response.status).to eq(403), "#{u.role} #{verb} #{path}"
        end
      end
    end

    it "mass assignment: role, tenant_id, site_id, user_id, owner e disabled_at ignorados" do
      fora = create(:user, email: "fora@teste.com")
      api(:patch, "/api/v1/me", membro, name: "Membro", role: "owner", tenant_id: fora.tenant_id, disabled_at: nil, owner: true)
      expect(membro.reload.slice(:role, :tenant_id)).to eq("role" => "member", "tenant_id" => tenant.id)

      api(:patch, "/api/v1/sites/#{casa.id}", dono, name: "Casa Seg", tenant_id: fora.tenant_id)
      expect(ActsAsTenant.without_tenant { casa.reload.tenant_id }).to eq(tenant.id)

      api(:post, "/api/v1/sites/#{casa.id}/areas", dono, name: "Sala", site_id: loja.id, tenant_id: fora.tenant_id)
      expect(within(tenant) { Area.find(data["id"]).site_id }).to eq(casa.id)

      api(:patch, "/api/v1/points/#{luz.id}", dono, name: "Luz normal", site_id: loja.id, device_id: SecureRandom.uuid)
      expect(within(tenant) { luz.reload.slice(:site_id, :device_id) }).to eq("site_id" => casa.id, "device_id" => amb[:pontos][0].device_id)

      api(:post, "/api/v1/sites/#{casa.id}/members", dono, user_id: fora.id, role: "owner")
      expect(response).to have_http_status(:not_found)

      api(:post, "/api/v1/company/invites", dono, role: "owner")
      expect(data["role"]).to eq("member")
    end

    it "achado corrigido (P4-a): o ponto de bateria do dispositivo precisa ser do mesmo local" do
      de_fora = within(tenant) { create(:point, device: create(:device, site: loja)) }
      device = luz.device
      api(:patch, "/api/v1/devices/#{device.id}", dono, battery_point_id: de_fora.id)
      expect(response).to have_http_status(:unprocessable_content)
      expect(within(tenant) { device.reload.battery_point_id }).to be_nil
      api(:patch, "/api/v1/devices/#{device.id}", dono, battery_point_id: luz.id)
      expect(response).to have_http_status(:ok)
    end

    it "achado corrigido (P4-b): anúncios Bluetooth e DHCP só pela chave do serviço, técnico+ ou administrador" do
      modo_completo_todos!
      within(tenant) { casa.integrations.create!(driver: "bluetooth", name: "BT") }
      corpo = { adverts: [ { mac: "A4:C1:38:00:00:09", rssi: -60, data: "" } ] }
      api(:post, "/api/v1/bluetooth/advertisements", na_casa("resident"), **corpo)
      expect(response).to have_http_status(:forbidden)
      api(:post, "/api/v1/dhcp/leases", membro, leases: [ { mac: "AA:BB:CC:DD:EE:FF", ip: "192.168.0.9" } ])
      expect(response).to have_http_status(:forbidden)

      api(:post, "/api/v1/bluetooth/advertisements", na_casa("technician"), **corpo)
      expect(response).to have_http_status(:ok)
      api(:post, "/api/v1/dhcp/leases", admin, leases: [])
      expect(response).to have_http_status(:ok)
    end

    it "per_page tem teto de 100" do
      api(:get, "/api/v1/sites?per_page=100000", dono)
      expect(json.dig("meta", "per_page")).to eq(100)
    end
  end

  describe "P6 chaves de serviço (2.6)" do
    def key(escopo) = { "X-Api-Key" => amb[:chaves].fetch(escopo) }
    def with_key(verb, path, escopo, **params) = send(verb, path, params: params, headers: key(escopo), as: :json)

    it "fora dos locais dela = 404; listas só com os locais dela" do
      with_key(:get, "/api/v1/sites", "read")
      expect(data.pluck("name")).to eq([ "Casa Seg" ])
      with_key(:get, "/api/v1/sites/#{loja.id}", "read")
      expect(response).to have_http_status(:not_found)
      with_key(:get, "/api/v1/sites/#{casa.id}", "read")
      expect(response).to have_http_status(:ok)
    end

    it "fora do escopo ou ação sem entrada em key_actions = 403" do
      with_key(:post, "/api/v1/points/#{luz.id}/commands", "read", command: "on")
      expect(response).to have_http_status(:forbidden)
      with_key(:get, "/api/v1/sites", "command")
      expect(response).to have_http_status(:forbidden)
      %w[read command write].each do |escopo|
        [ [ :get, "/api/v1/me" ], [ :post, "/api/v1/sites/#{casa.id}/areas" ], [ :get, "/api/v1/sites/#{casa.id}/members" ], [ :get, "/api/v1/api_keys" ] ].each do |verb, path|
          with_key(verb, path, escopo, name: "X")
          expect(response.status).to eq(403), "#{escopo} #{verb} #{path}"
        end
      end
    end

    it "command respeita o papel do dono da chave × risco; write só em ponto virtual" do
      with_key(:post, "/api/v1/points/#{portao.id}/commands", "command", command: "on")
      expect(response).to have_http_status(:accepted)

      _k, plain = ServiceApiKey.issue(convidado, name: "guest", scopes: %w[command], site_ids: [ casa.id ])
      post "/api/v1/points/#{luz.id}/commands", params: { command: "on" }, headers: { "X-Api-Key" => plain }, as: :json
      expect(response).to have_http_status(:accepted)
      post "/api/v1/points/#{fechadura.id}/commands", params: { command: "on" }, headers: { "X-Api-Key" => plain }, as: :json
      expect(response).to have_http_status(:forbidden)

      with_key(:post, "/api/v1/points/#{luz.id}/value", "write", value: "true")
      expect(response).to have_http_status(:ok)
      real = within(tenant) { create(:point, device: create(:device, site: casa, driver: "mqtt"), name: "Relé") }
      with_key(:post, "/api/v1/points/#{real.id}/value", "write", value: "true")
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "vencida, revogada ou de pessoa desativada = 401" do
      chave = ServiceApiKey.find_by_token(amb[:chaves]["read"])
      chave.update!(expires_at: 1.minute.ago)
      with_key(:get, "/api/v1/sites", "read")
      expect(response).to have_http_status(:unauthorized)

      ServiceApiKey.find_by_token(amb[:chaves]["command"]).revoke!
      with_key(:post, "/api/v1/points/#{luz.id}/commands", "command", command: "on")
      expect(response).to have_http_status(:unauthorized)

      dono.update!(disabled_at: Time.current) # sem o disable! (que também revoga tokens): só a chave
      with_key(:post, "/api/v1/points/#{luz.id}/value", "write", value: "true")
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "P7 pessoas e convites (2.7)" do
    it "web: admin não promove nem desativa; dono não vira dono de outro nem é desativado; membro não entra" do
      sign_in(admin)
      post "/configuracoes/pessoas/#{membro.id}", params: { _method: "patch", person: { role: "owner" } }
      post "/configuracoes/pessoas/#{dono.id}/ativar"
      patch "/configuracoes/pessoas/#{membro.id}/locais", params: { roles: { casa.id => "owner" } }
      expect([ membro.reload.role, dono.reload.disabled?, within(tenant) { casa.role_for(membro) } ]).to eq([ "member", false, "resident" ])

      sign_in(dono)
      patch "/configuracoes/pessoas/#{membro.id}", params: { person: { role: "owner" } }
      expect(membro.reload.role).to eq("member") # "owner" não é opção
      post "/configuracoes/pessoas/#{dono.id}/ativar"
      expect(dono.reload.disabled?).to be(false)

      sign_in(membro)
      get "/configuracoes/pessoas"
      expect(response).to redirect_to(root_path)
      patch "/configuracoes/pessoas/#{convidado.id}", params: { person: { role: "admin" } }
      expect(convidado.reload.role).to eq("member")
    end

    it "API: membro não muda papel no local; dono do local não mexe em gente de outra instalação; convite nunca é de dono" do
      modo_completo_todos!
      m = within(tenant) { SiteMembership.find_by!(site: casa, user: convidado) }
      api(:patch, "/api/v1/members/#{m.id}", membro, role: "owner")
      expect(response).to have_http_status(:forbidden)
      api(:patch, "/api/v1/members/#{m.id}", na_casa("technician"), role: "owner")
      expect(response).to have_http_status(:forbidden)
      expect(m.reload.role).to eq("guest")

      api(:post, "/api/v1/company/invites", admin, role: "admin")
      expect(response).to have_http_status(:forbidden)
    end

    it "achado corrigido (P7-a): o mesmo convite aceito duas vezes ao mesmo tempo cria uma conta só" do
      invite, = within(tenant) { Invite.generate!(created_by: dono, role: "member", site: casa, site_role: "guest") }
      a = ActsAsTenant.without_tenant { Invite.find(invite.id) }
      b = ActsAsTenant.without_tenant { Invite.find(invite.id) } # cópia carregada antes do primeiro aceite (pedido paralelo)
      expect { a.accept!(name: "Um", email: "um@teste.com", password: "12345678") }.to change(User, :count).by(1)
      expect { b.accept!(name: "Dois", email: "dois@teste.com", password: "12345678") }.to raise_error(Invite::AlreadyUsed)
      expect(User.where(email: %w[um@teste.com dois@teste.com]).count).to eq(1)
    end
  end
end
