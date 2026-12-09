require "rails_helper"

# issues#166: o "?" da moldura (Aprenda e Novidades), o modal depois de entrar e a API do app (/portal e /news).
RSpec.describe "Portal de aulas e novidades" do
  let(:user) { create(:user) }
  let(:ontem) { 1.day.ago.to_date.iso8601 }
  let(:novidades) do
    [ { slug: "w1", titulo: "Cenas com um toque", resumo: "Uma frase.", data: ontem, plataforma: "web", video: "https://x/w1.mp4", miniatura: "https://x/w1.jpg" },
      { slug: "w2", titulo: "Painel da sala", data: ontem, plataforma: "web", video: "https://x/w2.mp4" },
      { slug: "w3", titulo: "Avisos no celular", data: ontem, plataforma: "web", video: "https://x/w3.mp4" },
      { slug: "w4", titulo: "Atualizar a instalação", data: 2.days.ago.to_date.iso8601, plataforma: "web", papeis: %w[owner admin], video: "https://x/w4.mp4" },
      { slug: "a1", titulo: "No app", data: ontem, plataforma: "app", video: "https://x/a1.mp4" } ]
  end

  # Com um local, o Início abre o painel (sem local, a primeira configuração).
  let!(:site) { within(user.tenant) { create(:site, name: "Casa") } }

  before { user.update_columns(created_at: 10.days.ago) }

  def sign_in(u = user)
    post "/entrar", params: { email: u.email, password: "12345678" }
    follow_redirect! while response.redirect?
  end

  def home
    get "/"
    follow_redirect! while response.redirect?
  end

  describe "web: o ? da barra de cima" do
    it "mostra Aprenda e Novidades com o selo das não vistas" do
      sign_in # sem novidade publicada ao entrar: nenhum modal
      stub_portal_manifest(novidades)
      home
      expect(response.body).to include("ss-help-btn", "Ajuda, 4 novidades não vistas", "4 novas", %(href="/aprenda"), %(href="/novidades"))
    end

    it "sem novidade publicada, só Aprenda" do
      sign_in
      home
      expect(response.body).to include("ss-help-btn", %(href="/aprenda"))
      expect(response.body).not_to include(%(href="/novidades"), "ss-help-dot")
    end

    it "Aprenda leva ao portal; Novidades grava o visto e leva às novidades" do
      sign_in
      stub_portal_manifest(novidades)
      get "/aprenda"
      expect(response).to redirect_to("https://www.minhasuite.com/automacao/aprenda/")
      get "/novidades"
      expect(response).to redirect_to("https://www.minhasuite.com/automacao/novidades/")
      expect(user.reload.news_seen_ids).to contain_exactly("w1", "w2", "w3", "w4", "a1")
      home
      expect(response.body).not_to include("ss-help-dot", "novas")
    end

    it "pede login" do
      get "/novidades"
      expect(response).to redirect_to(%r{/entrar})
    end
  end

  describe "web: o modal depois de entrar" do
    before { stub_portal_manifest(novidades) }

    it "aparece uma vez na primeira tela, com 3 e o resto em Ver todas; não volta no reload" do
      sign_in
      expect(response.body).to include("novidades-apos-entrar", "ss-news-dialog", "Cenas com um toque", "https://x/w1.jpg",
                                       "Ver todas as novidades")
      expect(response.body).to match(/E mais 1 novidade/)
      expect(response.body).not_to include("No app")
      expect(user.reload.news_seen_ids).to contain_exactly("w1", "w2", "w3", "w4")
      home
      expect(response.body).not_to include("novidades-apos-entrar")
    end

    it "papel filtra: membro não vê a do dono" do
      member = create(:user, tenant: user.tenant, role: "member")
      member.update_columns(created_at: 10.days.ago)
      sign_in(member)
      expect(response.body).to include("novidades-apos-entrar", "Cenas com um toque")
      expect(response.body).not_to include("Atualizar a instalação")
      expect(response.body).not_to match(/E mais \d/)
    end

    it "sem novidade nova, nada aparece" do
      stub_portal_manifest([])
      sign_in
      expect(response.body).not_to include("novidades-apos-entrar")
    end

    it "site fora do ar: entra normal, sem modal" do
      stub_portal_manifest(status: 503)
      sign_in
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("novidades-apos-entrar")
    end

    it "com a segunda etapa, aparece depois do código (e não entre a senha e o código)" do
      user.update!(otp_secret: (secret = Mfa::Totp.new_secret), otp_enabled_at: Time.current)
      post "/entrar", params: { email: user.email, password: "12345678" }
      expect(response).to redirect_to("/entrar/codigo")
      follow_redirect!
      expect(response.body).not_to include("novidades-apos-entrar")
      post "/entrar/codigo", params: { code: Mfa::Totp.code(secret, Time.now.to_i / Mfa::Totp::STEP) }
      follow_redirect! while response.redirect?
      expect(response.body).to include("novidades-apos-entrar")
    end

    it "a volta pelo cookie ma_remember conta como entrar" do
      stub_portal_manifest([])
      sign_in
      stub_portal_manifest(novidades)
      cookies.delete("_minha_automacao_session")
      home
      expect(response.body).to include("novidades-apos-entrar")
    end

    it "não aparece na ponte do app" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_portal_manifest(novidades)
      post "/api/v1/screen/bridge", params: { to: "/configuracoes/aparencia" }, headers: auth_headers(user)
      get URI.parse(response.parsed_body.dig("data", "url")).request_uri
      follow_redirect! while response.redirect?
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("novidades-apos-entrar")
    end

    it "não aparece no quiosque (e a marca é consumida)" do
      post "/entrar", params: { email: user.email, password: "12345678" }
      get "/", params: { quiosque: 1 }
      expect(response.body).to include('data-controller="kiosk"')
      expect(response.body).not_to include("novidades-apos-entrar")
      get "/", params: { quiosque: 0 }
      expect(response.body).not_to include("novidades-apos-entrar")
    end

    it "não aparece nas telas lidas pelo app (AppScreen)" do
      get "/api/v1/screen", params: { path: "/configuracoes/aparencia" }, headers: auth_headers(user)
      expect(response.body).not_to include("novidades-apos-entrar")
    end
  end

  describe "API" do
    before { stub_portal_manifest(novidades) }

    it "GET /portal: páginas e não vistas; POST /portal/news_seen zera" do
      get "/api/v1/portal", params: { platform: "web" }, headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
      expect(data).to include("learn_url" => "https://www.minhasuite.com/automacao/aprenda/",
                              "news_url" => "https://www.minhasuite.com/automacao/novidades/",
                              "unseen_news" => 4, "latest_news_on" => ontem)
      get "/api/v1/portal", headers: auth_headers(user)
      expect(data["unseen_news"]).to eq(1) # padrão = app
      post "/api/v1/portal/news_seen", headers: auth_headers(user)
      expect(data["unseen_news"]).to eq(0)
      expect(user.reload.news_seen_ids).to contain_exactly("w1", "w2", "w3", "w4", "a1")
    end

    it "sem novidade publicada ou com o site fora do ar: news_url nulo e 200" do
      stub_portal_manifest([])
      get "/api/v1/portal", headers: auth_headers(user)
      expect(data).to include("news_url" => nil, "unseen_news" => 0)
      stub_portal_manifest(status: 500)
      get "/api/v1/news", headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
      expect(data).to include("items" => [], "total" => 0, "more" => 0)
    end

    it "GET /news: até 3 da plataforma pedida, filtradas pelo papel; POST /news/seen marca e zera" do
      get "/api/v1/news", params: { platform: "web" }, headers: auth_headers(user)
      expect(data["items"].pluck("id")).to eq(%w[w1 w2 w3])
      expect(data["items"].first).to include("title" => "Cenas com um toque", "summary" => "Uma frase.", "date" => ontem,
                                             "video_url" => "https://x/w1.mp4", "thumbnail_url" => "https://x/w1.jpg")
      expect(data).to include("more" => 1, "total" => 4, "all_url" => "https://www.minhasuite.com/automacao/novidades/")
      post "/api/v1/news/seen", params: { platform: "web", ids: %w[w1] }, headers: auth_headers(user), as: :json
      expect(data["total"]).to eq(3)
      post "/api/v1/news/seen", params: { platform: "web" }, headers: auth_headers(user), as: :json
      expect(data).to include("items" => [], "total" => 0, "more" => 0)
    end

    it "padrão é o app; o membro não vê a do dono" do
      get "/api/v1/news", headers: auth_headers(user)
      expect(data["items"].pluck("id")).to eq(%w[a1])
      member = create(:user, tenant: user.tenant, role: "member")
      member.update_columns(created_at: 10.days.ago)
      get "/api/v1/news", params: { platform: "web" }, headers: auth_headers(member)
      expect(data["items"].pluck("id")).to eq(%w[w1 w2 w3])
      expect(data["total"]).to eq(3)
    end

    it "modo cliente (morador) também usa o portal e as novidades, na web e na API" do
      morador = create(:user, tenant: user.tenant, role: "member")
      morador.update_columns(created_at: 10.days.ago)
      within(user.tenant) { create(:site_membership, site: site, user: morador, role: "resident") }
      expect(morador.reload).to be_client_mode
      get "/api/v1/portal", params: { platform: "web" }, headers: auth_headers(morador)
      expect(response).to have_http_status(:ok)
      expect(data["unseen_news"]).to eq(3)
      get "/api/v1/news", params: { platform: "web" }, headers: auth_headers(morador)
      expect(data["items"].pluck("id")).to eq(%w[w1 w2 w3])
      post "/api/v1/news/seen", params: { platform: "web" }, headers: auth_headers(morador), as: :json
      expect(response).to have_http_status(:ok)
      post "/api/v1/portal/news_seen", headers: auth_headers(morador)
      expect(response).to have_http_status(:ok)

      post "/entrar", params: { email: morador.email, password: "12345678" }
      get "/aprenda"
      expect(response).to redirect_to("https://www.minhasuite.com/automacao/aprenda/")
      get "/novidades"
      expect(response).to redirect_to("https://www.minhasuite.com/automacao/novidades/")
    end

    it "sem login, 401; chave de integração, 403" do
      %w[/api/v1/portal /api/v1/news].each do |path|
        get path
        expect(response).to have_http_status(:unauthorized)
      end
      key = { "X-Api-Key" => within(user.tenant) { ServiceApiKey.issue(user, name: "k", scopes: %w[read write command], site_ids: [ site.id ]).last } }
      get "/api/v1/portal", headers: key
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/news", headers: key
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/news/seen", headers: key
      expect(response).to have_http_status(:forbidden)
    end
  end
end
