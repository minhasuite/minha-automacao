module Api
  module V1
    module Eva
      # Rotas da Minha Eva (/api/v1/eva; contrato em minha-eva/docs/INTEGRACAO.md, minhasuite/issues#323). Só a chave
      # de integração (X-Api-Key, permissão `read`) que o Dono gerou para a Eva: o Bearer do app recebe 403. A pessoa é
      # o dono da chave; os locais, os da chave. Só lê.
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
