# Leitura da lista declarada das variáveis do servidor (`config/secrets/server_env.list`; issues#146 e #160).
# Ruby puro: usada pelo Rails (Secrets::Sources::ServerEnv, Secrets::ServerRotation) e pelo supervisor
# (supervisor/server.rb, que não carrega o Rails). O bin/ma-env lê o mesmo arquivo em awk.
module ServerEnvList
  PATH = File.expand_path("../config/secrets/server_env.list", __dir__)
  NAME = /\A[A-Z][A-Z0-9_]*\z/

  # auto        = o supervisor troca sozinho (bin/ma-rotate): gera o valor, regrava o .env, reinicia e volta se falhar
  # service_key = o valor é uma ServiceApiKey (o Rails cria a nova e manda ao supervisor; só revoga a antiga no sucesso)
  Var = Data.define(:name, :secret, :required, :no_expiry, :url, :auto, :service_key)

  module_function

  def vars(path = PATH)
    File.readlines(path).filter_map do |line|
      name, kind, *flags = line.sub(/#.*/, "").split
      next if name.nil? || name.empty?

      Var.new(name: name, secret: kind == "secret", required: flags.include?("required"), no_expiry: flags.include?("no_expiry"),
              url: flags.include?("url"), auto: flags.include?("auto"), service_key: flags.include?("service_key"))
    end.freeze
  end

  def auto(path = PATH) = vars(path).select { |v| v.secret && v.auto }
  def find_auto(name, path = PATH) = auto(path).find { |v| v.name == name.to_s }
end
