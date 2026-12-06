module ApiHelpers
  def auth_headers(user)
    _token, access, = ApiToken.issue(user)
    { "Authorization" => "Bearer #{access}" }
  end

  def json = JSON.parse(response.body)
  def data = json["data"]

  # Cadastro aberto como na demonstração (Signup, OPEN_SIGNUP=true): sem isso, com alguém já
  # cadastrado, conta nova só entra por convite.
  # Variável de verdade (não stub do ENV, que brigaria com o google_login_on!); o after limpa.
  def open_signup! = ENV.store("OPEN_SIGNUP", "true")

  # Executa o bloco dentro da empresa (factories de dado tenant-scoped).
  def within(tenant, &) = ActsAsTenant.with_tenant(tenant, &)
end

RSpec.configure do |config|
  config.include ApiHelpers
  config.after { ENV.delete("OPEN_SIGNUP") }
end
