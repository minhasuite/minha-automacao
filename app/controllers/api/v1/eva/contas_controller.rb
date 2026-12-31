module Api
  module V1
    module Eva
      # GET /api/v1/eva/conta — a conta é a instalação (`Tenant#eva_instalacao_id`, com o nome dela) e as empresas, os
      # locais da chave que o dono dela vê (seção 7 do contrato da Eva). O e-mail não é usado: a chave veio da troca do
      # código de ligação. A Eva recebe o mesmo na ligação; esta rota serve para conferir.
      class ContasController < BaseController
        self.key_actions = { show: "read" }

        def show
          tenant = current_user.tenant
          render_data({ existe: true, email_verified: true, vinculo: "confirmado", conta_id: tenant.eva_instalacao_id, nome: tenant.name,
                        empresas: visible_sites.order(:name).map { |s| { id: s.id.to_s, nome: s.name } } })
        end
      end
    end
  end
end
