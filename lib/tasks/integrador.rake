# Registro da instalação na central do integrador por código (issues#142), para o install.sh (MA_CODIGO/MA_CENTRAL):
#
#   docker compose exec -T -e MA_CODIGO -e MA_CENTRAL web bin/rails integrador:registrar
#
# O código vem do ambiente (nunca como argumento, que apareceria no `ps`). Já ligada (pelo .env ou por um registro
# anterior) = não registra de novo e avisa. Saída 0 se ligou ou já estava ligada, 1 se a central recusou de vez (ou o
# código está fora do formato) e 75 (EX_TEMPFAIL) se vale tentar de novo (sem rede, central fora do ar): o primeiro
# boot da imagem pronta (image/, issues#156) tenta de novo no 75 e só apaga o arquivo do código no 0 e no 1.
namespace :integrador do
  desc "Liga esta instalação à central do integrador pelo código de registro (MA_CODIGO; MA_CENTRAL opcional)"
  task registrar: :environment do
    if Integrator.reporting?
      puts "Esta instalação já está ligada à central (#{Integrator.name || Integrator.url}); nada a fazer. Para trocar, use Configurações → Sistema."
      next
    end

    code = ENV["MA_CODIGO"].to_s.strip
    abort "Defina MA_CODIGO com o código de registro que a central mostrou." if code.blank?

    name = Integrator.register!(ENV["MA_CENTRAL"], code)
    puts "Registrada na central como #{name}."
  rescue Integrator::Error => e
    warn "Não deu para registrar na central: #{e.message}"
    exit(e.retryable? ? 75 : 1)
  end
end
