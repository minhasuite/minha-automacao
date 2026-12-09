# Casa de demonstração: a mesma da instância de demonstração da VPS (revisão
# da Play) e da gravação dos vídeos (skill gravar-video, demo "casa"). Uma
# fonte só: os scripts da VPS (minha-infra/platform/minha-automacao-demo)
# chamam este arquivo depois de criar a conta do revisor.
#
#   bin/rails runner db/seeds/demo.rb <e-mail de um dono que já existe>
#
# 4 áreas, 10 aparelhos virtuais (driver "virtual", sem rede nem aparelho
# real), a coordenada da casa e a zona "Trabalho". Não cria usuário nem troca
# senha; marca a primeira configuração como concluída, para quem entra cair
# no Início com a casa. Idempotente: roda de novo sem duplicar. O seeds.rb
# não carrega este arquivo.
email = ARGV.first.to_s.strip
abort "uso: bin/rails runner db/seeds/demo.rb <e-mail de um dono que já existe>" if email.empty?
user = ActsAsTenant.without_tenant { User.find_by(email: email) }
abort "demo: não existe usuário #{email} (crie a conta antes)" unless user
abort "demo: #{email} não é dono da empresa" unless user.owner?

NOME_DA_CASA = "Casa de demonstração".freeze unless defined?(NOME_DA_CASA)

ActsAsTenant.with_tenant(user.tenant) do
  site = Site.find_or_create_by!(name: NOME_DA_CASA)
  SiteMembership.find_or_create_by!(site: site, user: user) { |m| m.role = "owner" }
  areas = %w[Sala Cozinha Quarto Varanda].to_h { |n| [ n, Area.find_or_create_by!(site: site, name: n) ] }
  slug = ->(t) { I18n.transliterate(t).downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_|_\z/, "") }
  dev = lambda do |area, name, points|
    d = Device.find_or_create_by!(site: site, name: name) { |x| x.area = areas[area]; x.driver = "virtual" }
    points.each do |pname, cap, value, extra|
      pt = Point.find_by(device: d, name: pname) ||
           Point.create!({ device: d, site: site, name: pname, capability: cap, key: "#{slug.(name)}.#{slug.(pname)}" }.merge(extra || {}))
      pt.report!(value) unless value.nil?
    end
  end
  dev.("Sala", "Luz da sala", [ [ "Luz", "onoff", true ] ])
  dev.("Sala", "Abajur", [ [ "Brilho", "dimmer", 60 ] ])
  dev.("Sala", "Ar-condicionado", [ [ "Ligado", "onoff", false ], [ "Temperatura alvo", "setpoint", 23, { unit: "°C", min: 16, max: 30 } ] ])
  dev.("Sala", "Sensor da sala", [ [ "Temperatura", "measure", 24.6, { unit: "°C" } ], [ "Umidade", "measure", 58, { unit: "%" } ] ])
  dev.("Cozinha", "Luz da cozinha", [ [ "Luz", "onoff", false ] ])
  dev.("Cozinha", "Tomada da cafeteira", [ [ "Tomada", "onoff", false ], [ "Potência", "measure", 0, { unit: "W" } ] ])
  dev.("Quarto", "Luz do quarto", [ [ "Luz", "onoff", false ] ])
  dev.("Quarto", "Janela do quarto", [ [ "Aberta", "contact", false ] ])
  dev.("Varanda", "Luz da varanda", [ [ "Luz", "onoff", true ] ])
  dev.("Varanda", "Sensor de movimento", [ [ "Movimento", "motion", false ] ])

  # Casa: Av. Paulista (São Paulo). Trabalho: ~2 km dali.
  site.update!(latitude: -23.5614, longitude: -46.6559)
  unless site.points.where(helper: "zone", name: "Trabalho").exists?
    pt = HelperTypes.build(site, HelperTypes.plugin("zone"))
    ok = HelperTypes.save(pt, { "name" => "Trabalho", "latitude" => "-23.5874", "longitude" => "-46.6576", "radius_m" => "300" })
    abort "demo: zona Trabalho: #{pt.errors.full_messages.join(', ')}" unless ok
  end

  Onboarding.finish!(user.tenant) if Onboarding.state(user.tenant)["finished_at"].blank?
  puts "demo: #{NOME_DA_CASA} de #{email}: #{Device.where(site: site, driver: "virtual").where(external_id: nil).count} aparelhos, " \
       "#{Point.where(site: site, helper: nil).count} pontos, #{Area.where(site: site).count} áreas, " \
       "zonas #{site.points.where(helper: 'zone').pluck(:name).join(', ')}"
end
