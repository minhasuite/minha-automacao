# Comandos pela Minha Eva (minhasuite/issues#330): liga ou desliga o escopo `command` na chave que a instalação mandou à
# Eva (a de "Minha Eva (perguntas)"). Com ele, a Eva oferece comandar_ponto e acionar_cena, sempre com o cartão de
# confirmação; portão, fechadura, sirene, alarme e o que é sensível continuam só no Minha Automação.
#   bin/rails "eva:comandos[ligar]"     bin/rails "eva:comandos[desligar]"
namespace :eva do
  desc "Liga ou desliga os comandos pela Minha Eva (escopo command na chave da Eva): eva:comandos[ligar|desligar]"
  task :comandos, [ :acao ] => :environment do |_t, args|
    on = { "ligar" => true, "desligar" => false }.fetch(args[:acao].to_s) { abort "Use eva:comandos[ligar] ou eva:comandos[desligar]." }
    chaves = ActsAsTenant.without_tenant do
      Integration.where(driver: "eva").filter_map { |i| Integrations::EvaPlugin.command_scope!(i, on) }
    end
    abort "Nenhuma chave da Minha Eva ativa: ligue a Eva com o código antes." if chaves.empty?
    puts "Comandos pela Minha Eva #{on ? 'ligados' : 'desligados'} em #{chaves.size} chave(s)."
  end
end
