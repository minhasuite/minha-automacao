# Revisão de segurança (docs/seguranca.md). Só em desenvolvimento e teste: as duas recusam produção.
namespace :seguranca do
  desc "Cria (ou refaz) a instalação descartável da revisão de segurança: papéis, locais, pontos, chaves e Alexa"
  task ambiente: :environment do
    Seguranca::Ambiente.criar!
  end

  desc "Apaga a instalação da revisão de segurança"
  task zerar: :environment do
    Seguranca::Ambiente.zerar!
  end
end
