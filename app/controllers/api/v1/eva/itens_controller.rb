module Api
  module V1
    module Eva
      # Rotas do cartão de comando (seção 3.3 do contrato da Eva; minhasuite/issues#330): consultar, confirmar e recusar
      # o EvaItem que a ferramenta de escrita criou. Só a chave da Eva com `command`, e só os itens criados por ela.
      # `conta_id` é o id da instalação (o do vínculo na Eva, como nas ferramentas) e `empresa_id`, o local do item, um
      # dos locais da chave; fora disso, `404 nao_encontrado`. Não há /editar: o cartão vai com `editar_url: null` e a
      # Eva refaz o pedido.
      class ItensController < BaseController
        self.key_actions = { show: "command", confirmar: "command", recusar: "command" }

        def show = with_item { |item, comandos| comandos.consultar(item) }
        def confirmar = with_item { |item, comandos| comandos.confirmar(item, params[:versao]) }
        def recusar = with_item { |item, comandos| comandos.recusar(item, params[:motivo]) }

        private

        # O item travado (dois confirmar ao mesmo tempo comandam uma vez só). A recusa é resgatada DENTRO do lock: o
        # estado que ela gravou (vencido, falhou) fica, em vez de voltar com a transação.
        def with_item
          item = EvaItem.find_by(id: params[:id].to_s, service_api_key_id: @service_key.id) if params[:id].to_s.match?(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
          site = item && visible_sites.find_by(id: item.site_id)
          unless site && params[:conta_id].to_s == current_user.tenant.eva_instalacao_id && params[:empresa_id].to_s == item.site_id.to_s
            return render_error(:nao_encontrado, "Esse pedido não existe no Minha Automação.", status: :not_found)
          end

          resultado = item.with_lock do
            yield item, ::Eva::Comandos.new(site, key: @service_key, user: current_user)
          rescue ::Eva::Comandos::Recusa => e
            e
          end
          return render_data(resultado) unless resultado.is_a?(::Eva::Comandos::Recusa)

          render json: { error: { code: resultado.code, message: resultado.message, **resultado.extra } }, status: resultado.status
        end
      end
    end
  end
end
