require "rails_helper"

# Revisão de segurança, parte 3 (docs/seguranca.md, item 3.11): saídas para endereço digitado e a
# demonstração da VPS. Os clientes HTTP de endereço digitado passam pelo SafeHttp; os da rede local
# conectam em IP privado por natureza, então a demonstração (na rede dos outros produtos da VPS)
# sobe com o cadastro fechado. A conta do revisor da Play, que já existe, continua entrando.
RSpec.describe "Segurança: saídas e demonstração" do
  it "D1 clientes HTTP de endereço digitado passam pelo SafeHttp" do
    %w[
      app/services/automations/action_types/http_action.rb app/services/integrations/calendar_plugin.rb
      app/services/weather/providers/open_meteo.rb app/services/ai/providers/ollama.rb app/services/ai/audio.rb
      app/services/integrations/home_assistant_plugin.rb app/services/integrations/ha_migration.rb
      app/services/integrations/http_messenger_plugin.rb app/services/app_repos.rb
    ].each do |file|
      expect(File.read(Rails.root.join(file))).to include("SafeHttp."), file
    end
    # Provedores de IA de host fixo só recebem endereço digitado quando são `custom_url` (Ollama, áudio local).
    expect(Ai::Providers::Openai.custom_url?).to be(false)
    expect(Ai::Providers::Gemini.custom_url?).to be(false)
    expect(ActsAsTenant.with_tenant(create(:tenant)) { AiAccount.new(provider: "openai", base_url: "http://10.0.0.1").client }.instance_variable_get(:@base_url)).to eq(Ai::Providers::Openai.base_url)
  end

  it "D2 a demonstração sobe com o cadastro fechado, fixo no compose" do
    compose = YAML.safe_load_file(Rails.root.join("docker-compose.demo.yml"), aliases: true)
    expect(compose.dig("services", "minha-automacao-web", "environment", "OPEN_SIGNUP")).to eq("false")
    expect(compose.dig("services", "minha-automacao-worker", "environment", "OPEN_SIGNUP")).to eq("false")
  end

  it "D3 com o cadastro fechado ninguém cria conta, e a conta do revisor (já existente) entra na web e no app" do
    anterior = ENV.fetch("OPEN_SIGNUP", nil)
    ENV["OPEN_SIGNUP"] = "false"
    revisor = create(:user, email: "revisor.play@exemplo.com", password: "SenhaDoRevisor1")
    Onboarding.finish!(revisor.tenant)

    expect { post "/api/v1/auth/signup", params: { name: "Visita", email: "visita@ex.com", password: "12345678" } }.not_to change(Tenant, :count)
    expect(response).to have_http_status(:forbidden)
    expect { post "/criar-conta", params: { name: "Visita", company: "Casa", email: "visita2@ex.com", password: "12345678" } }.not_to change(Tenant, :count)

    post "/api/v1/auth/login", params: { email: revisor.email, password: "SenhaDoRevisor1" }
    expect(response).to have_http_status(:created)
    post "/entrar", params: { email: revisor.email, password: "SenhaDoRevisor1" }
    expect(response).to redirect_to("/")
  ensure
    ENV["OPEN_SIGNUP"] = anterior
  end
end
