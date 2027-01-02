module Api
  module V1
    module Eva
      # Rotas da Minha Eva (/api/v1/eva; contrato em minha-eva/docs/INTEGRACAO.md, seção 7, minhasuite/issues#323). Só a
      # chave de integração (X-Api-Key, permissão `read`) que o canal Minha Eva emite ao ligar por código
      # (Integrations::EvaPlugin) e manda à Eva: o Bearer do app recebe 403. A pessoa é o dono da chave; os locais, os
      # da chave. A escrita (cartão de comando, minhasuite/issues#330) precisa também de `command`.
      class BaseController < Api::V1::BaseController
        before_action :require_service_key!

        private

        def require_service_key!
          return if @service_key

          render_error(:forbidden, "Esta rota é só para a chave de integração da Minha Eva.", status: :forbidden)
        end
      end
    end
  end
end
