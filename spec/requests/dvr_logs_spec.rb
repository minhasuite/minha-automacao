require "rails_helper"

# Página do aparelho com os reinícios lidos do log do DVR (issues#148), na web e no app (AppScreen): conta do log
# só para técnico+, senha que nunca vaza (HTML, JSON da API, export), estados da seção e o "Ler agora" com limite.
RSpec.describe "Log do DVR na página do aparelho" do
  let(:owner) { create(:user, role: "owner") }
  let(:tenant) { owner.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa", timezone: "America/Sao_Paulo") } }
  let(:technician) { member("technician") }
  # Convidado fora do modo cliente (técnico noutro local): a página do aparelho abre e vale o papel neste local.
  let(:guest) { modo_completo!(member("guest")) }
  let!(:dvr) do
    within(tenant) do
      create(:device, site: site, driver: "go2rtc", name: "Teste DVR", credential: "senha-video",
                      address: { "host" => "dvr.exemplo.test", "username" => "limitada", "events" => "dahua" })
    end
  end
  let(:stored) do
    { "reboots" => [ { "at" => "2026-12-06T06:12:00Z", "reason" => "power", "raw" => "SystemStartUp", "probable" => true },
                     { "at" => "2026-12-05T04:00:00Z", "reason" => "unknown", "raw" => "ColdReset" },
                     { "at" => "2026-12-04T04:02:00Z", "reason" => "scheduled", "raw" => "AutoMaintain" } ],
      "last" => { "at" => "2026-12-06T12:00:00Z", "result" => "ok", "found" => 3 }, "read_at" => "2026-12-06T12:00:00Z" }
  end

  def member(role) = create(:user, tenant: tenant, role: "member").tap { |u| within(tenant) { create(:site_membership, site: site, user: u, role: role) } }
  def sign_in(u) = post("/entrar", params: { email: u.email, password: "12345678" })
  def configure!(state = stored) = within(tenant) { dvr.update!(log_username: "admin", log_password: "senha-secreta-log", log_state: state) }

  it "sem conta: o técnico vê o convite com link para editar; o convidado só vê a leitura desligada" do
    sign_in(technician)
    get "/dispositivos/#{dvr.id}"
    expect(response.body).to include("Reinícios do DVR", "Configurar a conta do log", "/dispositivos/#{dvr.id}/editar#conta-do-log")
    expect(response.body).not_to include("Ler agora")

    sign_in(guest)
    get "/dispositivos/#{dvr.id}"
    expect(response.body).to include("Reinícios do DVR", "Leitura do log desligada.")
    expect(response.body).not_to include("Configurar a conta do log")
  end

  it "o técnico grava a conta, a senha fica cifrada e nunca volta para a tela; em branco mantém" do
    sign_in(technician)
    get "/dispositivos/#{dvr.id}/editar"
    expect(response.body).to include("Conta do log (opcional)", "Usuário administrador", "Senha do administrador")
    patch "/dispositivos/#{dvr.id}", params: { device: { name: "Teste DVR", log_username: "admin", log_password: "senha-secreta-log" } }
    expect(response).to redirect_to("/dispositivos/#{dvr.id}")
    dvr.reload
    expect([ dvr.log_username, dvr.log_credential, dvr.credential ]).to eq([ "admin", "senha-secreta-log", "senha-video" ])
    get "/dispositivos/#{dvr.id}/editar"
    expect(response.body).to include("Trocar a senha", "Senha definida.", "Deixe em branco para manter")
    expect(response.body).not_to include("senha-secreta-log")
    patch "/dispositivos/#{dvr.id}", params: { device: { name: "Teste DVR", log_username: "admin", log_password: "" } }
    expect(dvr.reload.log_credential).to eq("senha-secreta-log")
  end

  it "o convidado não edita a conta nem pede leitura" do
    configure!
    sign_in(guest)
    patch "/dispositivos/#{dvr.id}", params: { device: { log_username: "outro", log_password: "x" } }
    expect(response).to have_http_status(:not_found).or have_http_status(:forbidden).or redirect_to(%r{/})
    expect(dvr.reload.log_username).to eq("admin")
    expect { post "/dispositivos/#{dvr.id}/ler-log" }.not_to have_enqueued_job(DvrLogReadJob)
  end

  it "lista os reinícios guardados; código bruto do desconhecido só para o técnico; a senha não vaza" do
    configure!
    sign_in(technician)
    get "/dispositivos/#{dvr.id}"
    body = response.body
    expect(body).to include("Provável queda de energia", "Desconhecido", "Reinício agendado", "06/12/2026 03:12", "ColdReset", "Ler agora")
    expect(body).to include("3 reinícios encontrados")
    expect(body).not_to include("senha-secreta-log")

    sign_in(guest)
    get "/dispositivos/#{dvr.id}"
    expect(response.body).to include("Provável queda de energia", "Desconhecido")
    expect(response.body).not_to include("ColdReset", "Ler agora", "senha-secreta-log")
  end

  it "estados: lendo, nada encontrado, nunca lido e cada erro com a causa" do
    configure!(stored.merge("queued_at" => Time.current.iso8601))
    sign_in(technician)
    get "/dispositivos/#{dvr.id}"
    expect(response.body).to include("Lendo o log do DVR")
    expect(response.body).not_to include("Ler agora")
    expect(response.body).to include('data-controller="ss-reload"')

    configure!({ "last" => { "at" => Time.current.iso8601, "result" => "ok", "found" => 0 } })
    get "/dispositivos/#{dvr.id}"
    expect(response.body).to include("Nenhum reinício no log no período lido.", "nenhum reinício novo")

    configure!({})
    get "/dispositivos/#{dvr.id}"
    expect(response.body).to include("Clique em Ler agora para ver os últimos 7 dias.")

    { "auth" => "Senha recusada", "offline" => "Sem resposta", "invalid" => "Resposta fora do formato" }.each do |result, text|
      configure!({ "last" => { "at" => Time.current.iso8601, "result" => result, "found" => 0 }, "paused_until" => (1.hour.from_now.iso8601 if result == "auth") }.compact)
      get "/dispositivos/#{dvr.id}"
      expect(response.body).to include(text, "Última leitura:")
      expect(response.body).not_to include("nenhum reinício novo")
      expect(response.body).to include("A leitura volta depois das") if result == "auth"
    end
  end

  it "Ler agora põe a leitura na fila e respeita o limite e a pausa" do
    freeze_time
    configure!({})
    sign_in(technician)
    expect { post "/dispositivos/#{dvr.id}/ler-log" }.to have_enqueued_job(DvrLogReadJob).with(dvr.id, nil)
    expect(flash[:notice]).to eq("Leitura do log pedida. Volte em instantes para ver os reinícios.")
    expect { post "/dispositivos/#{dvr.id}/ler-log" }.not_to have_enqueued_job(DvrLogReadJob)
    # Primeira leitura ainda na fila (sem read_at): a hora é a da fila + 5 min, no fuso do local.
    expect(flash[:alert]).to eq("O log foi lido há pouco. Tente de novo depois das #{(Time.current + 5.minutes).in_time_zone("America/Sao_Paulo").strftime("%H:%M")}.")

    configure!({ "paused_until" => 30.minutes.from_now.iso8601 })
    post "/dispositivos/#{dvr.id}/ler-log"
    expect(flash[:alert]).to start_with("A senha da conta do log foi recusada.")

    within(tenant) { dvr.update!(log_username: "") }
    post "/dispositivos/#{dvr.id}/ler-log"
    expect(flash[:alert]).to eq("Leitura do log desligada.")
  end

  it "aparelho que não é DVR não tem a seção nem os campos" do
    cam = within(tenant) { create(:device, site: site, driver: "go2rtc", name: "Teste Câmera", address: { "host" => "cam.exemplo.test" }) }
    sign_in(technician)
    get "/dispositivos/#{cam.id}"
    expect(response.body).not_to include("Reinícios do DVR")
    get "/dispositivos/#{cam.id}/editar"
    expect(response.body).not_to include("Conta do log")
    patch "/dispositivos/#{cam.id}", params: { device: { name: "Teste Câmera", log_username: "admin", log_password: "x" } }
    expect(cam.reload.log_credential).to be_nil
  end

  it "a API e o export não levam a senha; o usuário do log fica oculto para o convidado" do
    configure!
    get "/api/v1/devices/#{dvr.id}", headers: auth_headers(guest)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("senha-secreta-log", "log_credential", "\"admin\"")
    expect(data.dig("address", "log_username")).to eq(Sensitive::MASK)

    get "/api/v1/devices/#{dvr.id}", headers: auth_headers(technician)
    expect(data.dig("address", "log_username")).to eq("admin")
    expect(response.body).not_to include("senha-secreta-log", "log_credential")

    export = Accounts::ExportData.call(tenant, owner).to_json
    expect(export).not_to include("senha-secreta-log")
  end

  # O app mostra a página pelas telas do servidor. APPWEB_DUMP=dir grava as páginas (fixtures das capturas do app).
  it "o app vê a mesma seção pelo AppScreen, sem a senha" do
    configure!
    dir = ENV["APPWEB_DUMP"].presence
    FileUtils.mkdir_p(dir) if dir
    { "dispositivo_dvr_log" => technician, "dispositivo_dvr_log_convidado" => guest }.each do |name, u|
      get "/api/v1/screen", params: { path: "/dispositivos/#{dvr.id}" }, headers: auth_headers(u)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Reinícios do DVR", "Provável queda de energia")
      expect(response.body).not_to include("senha-secreta-log")
      File.write("#{dir}/#{name}.json", JSON.pretty_generate(response.parsed_body)) if dir
    end
    # Cada reinício vira um item com título, data e (técnico) o código em parágrafos separados.
    get "/api/v1/screen", params: { path: "/dispositivos/#{dvr.id}" }, headers: auth_headers(technician)
    items = []
    walk = ->(b) { items << b if b["t"] == "item"; Array(b["c"]).each { |c| walk.(c) } }
    response.parsed_body.dig("data", "page", "blocks").each { |b| walk.(b) }
    texts = items.map { |i| i["c"].map { |pa| pa["runs"].map { |r| r["s"] }.join } }
    expect(texts).to include([ "Provável queda de energia", "06/12/2026 03:12" ], [ "Desconhecido", "05/12/2026 01:00", "ColdReset", "código no log" ])
    get "/api/v1/screen", params: { path: "/dispositivos/#{dvr.id}/editar" }, headers: auth_headers(technician)
    expect(response.body).to include("Conta do log (opcional)")
    expect(response.body).not_to include("senha-secreta-log")
  end
end
