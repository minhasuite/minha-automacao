# Ambiente da revisão de segurança (docs/seguranca.md): uma instalação descartável, só em dev/teste, com
# os papéis e as credenciais que o teste precisa. Idempotente: roda de novo e as chaves e o vínculo da
# Alexa são refeitos (as antigas caem); senhas só de dev, no padrão do db/seeds/test_user.rb.
#   bin/rails seguranca:ambiente   → cria/atualiza e mostra logins e chaves no terminal
#   bin/rails seguranca:zerar      → apaga a instalação inteira
module Seguranca
  module Ambiente
    TENANT = "Instalação de segurança (teste)".freeze
    SENHA = "12345678".freeze
    PESSOAS = { dono: [ "seg.dono@teste.com", "Dono Seg", "owner" ], admin: [ "seg.admin@teste.com", "Admin Seg", "admin" ],
                membro: [ "seg.membro@teste.com", "Membro Seg", "member" ], convidado: [ "seg.convidado@teste.com", "Convidado Seg", "member" ] }.freeze
    # Papel por local: membro mora na Casa e é só convidado na Loja; o convidado é o contrário (operador na Loja).
    PAPEIS = { "Casa Seg" => { membro: "resident", convidado: "guest" }, "Loja Seg" => { membro: "guest", convidado: "operator" } }.freeze
    PONTOS = [ [ "Luz normal", "normal" ], [ "Fechadura sensível", "sensitive" ], [ "Portão crítico", "critical" ] ].freeze
    ALEXA_REDIRECT = "https://layla.amazon.com/api/skill/link/seguranca-teste".freeze

    module_function

    def recusar_producao!
      abort "seguranca:ambiente é só para desenvolvimento e teste: recusado em produção." if Rails.env.production?
    end

    # → hash com o que foi criado (pessoas, locais, pontos, chaves em claro, access da Alexa).
    def criar!(out: $stdout)
      recusar_producao!
      tenant = Tenant.find_by(name: TENANT) || Tenant.create!(name: TENANT, city: "Brasília", uf: "DF", ibge_code: "5300108")
      pessoas = PESSOAS.transform_values do |(email, nome, papel)|
        user = User.find_by(email: email) || User.new(email: email)
        raise "#{email} já existe em outra instalação" if user.persisted? && user.tenant_id != tenant.id

        user.update!(tenant: tenant, name: nome, role: papel, password: SENHA, disabled_at: nil)
        user
      end
      resultado = ActsAsTenant.with_tenant(tenant) { montar!(tenant, pessoas) }
      Onboarding.finish!(tenant)
      mostrar(out, resultado)
      resultado
    end

    def montar!(_tenant, pessoas)
      locais = PAPEIS.to_h do |nome, papeis|
        site = Site.find_or_create_by!(name: nome)
        papeis.each { |quem, papel| SiteMembership.find_or_initialize_by(site: site, user: pessoas[quem]).update!(role: papel, expires_at: nil) }
        [ nome, site ]
      end
      casa = locais.fetch("Casa Seg")
      device = Device.find_or_create_by!(site: casa, name: "Bancada de teste") { |d| d.driver = "virtual" }
      pontos = PONTOS.map do |nome, risco|
        key = "bancada_de_teste.#{I18n.transliterate(nome).downcase.gsub(/[^a-z0-9]+/, '_')}"
        Point.find_by(site: casa, key: key)&.tap { |p| p.update!(risk: risco) } ||
          Point.create!(device: device, site: casa, name: nome, key: key, capability: "onoff", risk: risco)
      end
      dono = pessoas[:dono]
      dono.service_api_keys.active.where("name LIKE 'seg-%'").find_each(&:revoke!)
      chaves = ServiceApiKey::KNOWN_SCOPES.to_h { |escopo| [ escopo, ServiceApiKey.issue(dono, name: "seg-#{escopo}", scopes: [ escopo ], site_ids: [ casa.id ]).last ] }
      dono.api_tokens.active.alexa.find_each(&:revoke!)
      code = ApiToken.alexa_code!(dono, casa, ALEXA_REDIRECT)
      _token, alexa, = ApiToken.redeem_alexa_code(code, ALEXA_REDIRECT)
      { pessoas: pessoas, locais: locais, pontos: pontos, chaves: chaves, alexa: alexa }
    end

    def mostrar(out, r)
      out.puts "Instalação \"#{TENANT}\" pronta (só dev). Senha de todos: #{SENHA}"
      r[:pessoas].each { |quem, u| out.puts format("  %-10s %-26s papel %s", quem, u.email, u.role) }
      PAPEIS.each { |local, papeis| out.puts "  #{local}: #{papeis.map { |q, p| "#{q}=#{p}" }.join(', ')} (dono e admin: owner)" }
      out.puts "  Pontos (Casa Seg, driver virtual): #{r[:pontos].map { |p| "#{p.key} [#{p.risk}]" }.join(', ')}"
      out.puts "  Chaves de integração (X-Api-Key, só a Casa Seg; aparecem só agora):"
      r[:chaves].each { |escopo, plain| out.puts "    #{escopo.ljust(8)} #{plain}" }
      out.puts "  Alexa (Bearer em POST /alexa/smart_home, 30 min): #{r[:alexa]}"
    end

    # → true se apagou alguma coisa.
    def zerar!(out: $stdout)
      recusar_producao!
      tenant = Tenant.find_by(name: TENANT)
      unless tenant
        out.puts "Nada a zerar."
        return false
      end

      Accounts::DestroyCompany.call(tenant)
      out.puts "Instalação \"#{TENANT}\" apagada."
      true
    end
  end
end
