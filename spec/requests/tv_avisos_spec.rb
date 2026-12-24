require "rails_helper"

# Avisos na tela da TV (minha-automacao-app#30): registro do aparelho `tv`, "Mostrar na TV" em Meus aparelhos
# (web e app pelo AppScreen) e o clear quando o aviso é lido em outro aparelho.
RSpec.describe "Avisos na TV" do
  include ActionCable::TestHelper

  let(:owner) { create(:user, name: "Dona") }
  let(:tenant) { owner.tenant }

  def sign_in(u = owner) = post("/entrar", params: { email: u.email, password: "12345678" })

  describe "registro pela API" do
    it "registra a TV com o id de instalação, reatribui e remove como o celular" do
      post "/api/v1/device_tokens", params: { token: "inst-tv-1", platform: "tv" }, headers: auth_headers(owner)
      expect(response).to have_http_status(:created)
      expect(data).to eq("token" => "inst-tv-1", "platform" => "tv", "show_on_tv" => true)
      expect(owner.device_tokens.sole).to have_attributes(platform: "tv", show_on_tv: true)

      post "/api/v1/device_tokens", params: { token: "x", platform: "geladeira" }, headers: auth_headers(owner)
      expect(response).to have_http_status(:unprocessable_content)

      delete "/api/v1/device_tokens/inst-tv-1", headers: auth_headers(owner)
      expect(owner.device_tokens).to be_empty
    end
  end

  describe "Meus aparelhos" do
    let!(:tv) { owner.device_tokens.create!(token: "inst-tv-1", platform: "tv") }
    let!(:phone) { owner.device_tokens.create!(token: "fcm-1", platform: "android") }

    it "web: a TV aparece com o Mostrar na TV; desliga, liga e remove" do
      sign_in
      get "/configuracoes/aparelhos"
      expect(response.body).to include("TV com o app Minha Automação", "Mostrar na TV", "tv-switch-#{tv.id}", "App Minha Automação (Android)")
      expect(response.body.scan("tv-switch-").size).to eq(1) # o celular não tem a chave

      patch "/configuracoes/aparelhos/app/#{tv.id}", params: { show_on_tv: false }
      expect(response).to redirect_to("/configuracoes/aparelhos")
      expect(tv.reload.show_on_tv).to be false
      within(tenant) do
        expect { Push::Tv.deliver(owner, Push::Message.new(Notifier.notify!(kind: "aviso", title: "Oi", push: false), owner)) }
          .not_to have_broadcasted_to(tv.tv_stream)
      end
      patch "/configuracoes/aparelhos/app/#{tv.id}", params: { show_on_tv: true }
      expect(tv.reload.show_on_tv).to be true

      patch "/configuracoes/aparelhos/app/#{phone.id}", params: { show_on_tv: false }
      expect(response).to have_http_status(:not_found)

      delete "/configuracoes/aparelhos/app/#{tv.id}"
      expect(DeviceToken.exists?(tv.id)).to be false
    end

    it "outra pessoa não mexe na TV de ninguém" do
      other = create(:user, tenant: tenant, role: "admin")
      sign_in(other)
      patch "/configuracoes/aparelhos/app/#{tv.id}", params: { show_on_tv: false }
      expect(response).to have_http_status(:not_found)
      delete "/configuracoes/aparelhos/app/#{tv.id}"
      expect(response).to have_http_status(:not_found)
      expect(tv.reload.show_on_tv).to be true
    end

    it "app: a mesma tela pelo AppScreen, com a chave que desliga" do
      get "/api/v1/screen", params: { path: "/configuracoes/aparelhos" }, headers: auth_headers(owner)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("TV com o app Minha Automação", "Mostrar na TV")
      post "/api/v1/screen", params: { path: "/configuracoes/aparelhos/app/#{tv.id}", method: "patch", fields: [ [ "show_on_tv", "false" ] ] },
                             headers: auth_headers(owner), as: :json
      expect(response.parsed_body.dig("meta", "status")).to eq(200)
      expect(tv.reload.show_on_tv).to be false
    end
  end

  describe "lido em outro aparelho, o cartão some da TV" do
    let!(:tv) { owner.device_tokens.create!(token: "inst-tv-1", platform: "tv") }
    let(:n) { within(tenant) { Notifier.notify!(kind: "aviso", title: "Vazamento", push: false, data: { "priority" => "critical" }) } }
    let(:clear) { a_hash_including("type" => "clear", "tag" => "critico-#{n.id}", "notification_id" => n.id) }

    it "marcar lido pela API manda o clear uma vez" do
      n
      expect { patch "/api/v1/notifications/#{n.id}/read", headers: auth_headers(owner) }.to have_broadcasted_to(tv.tv_stream).with(clear)
      expect { patch "/api/v1/notifications/#{n.id}/read", headers: auth_headers(owner) }.not_to have_broadcasted_to(tv.tv_stream)
    end

    it "marcar todas (API e web) e o ma-read do push mandam o clear" do
      n
      expect { patch "/api/v1/notifications/read", headers: auth_headers(owner) }.to have_broadcasted_to(tv.tv_stream).with(clear)
      other = within(tenant) { Notifier.notify!(kind: "aviso", title: "Outro", push: false, data: { "tag" => "t1" }) }
      expect { post "/push/resposta", params: { token: other.action_token(owner), action_id: Notification::READ_ACTION } }
        .to have_broadcasted_to(tv.tv_stream).with(a_hash_including("type" => "clear", "tag" => "t1"))
      third = within(tenant) { Notifier.notify!(kind: "aviso", title: "Terceiro", push: false) }
      sign_in
      expect { patch "/notificacoes/todas-lidas" }.to have_broadcasted_to(tv.tv_stream).with(a_hash_including("notification_id" => third.id))
    end
  end
end
