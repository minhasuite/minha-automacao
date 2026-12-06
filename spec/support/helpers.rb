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

  # issues#126: técnico num local à parte ("Zz Oficina", último pelo nome) tira a pessoa do modo cliente
  # (User#client_mode?), para o spec conferir o papel dela NO local (abaixo de técnico) nas telas técnicas.
  def modo_completo!(user)
    within(user.tenant) { SiteMembership.create!(site: Site.create!(name: "Zz Oficina #{SecureRandom.hex(3)}"), user: user, role: "technician") }
    user.reload
  end
end

RSpec.configure do |config|
  config.include ApiHelpers
  config.after { ENV.delete("OPEN_SIGNUP") }
end
