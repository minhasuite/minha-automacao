module Api
  module V1
    module Eva
      # GET /api/v1/eva/conta — a conta é a do dono da chave e as empresas, os locais da chave que ele vê (seção 1 do
      # contrato, "Produto por instalação"). O e-mail não é usado: a pessoa colou a chave na Eva.
      class ContasController < BaseController
        self.key_actions = { show: "read" }

        def show
          render_data({ existe: true, email_verified: true, vinculo: "confirmado", conta_id: current_user.id.to_s,
                        empresas: visible_sites.order(:name).map { |s| { id: s.id.to_s, nome: s.name } } })
        end
      end
    end
  end
end
