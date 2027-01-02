module Api
  module V1
    module Eva
      # GET /api/v1/eva/ferramentas e POST /api/v1/eva/ferramentas/:nome (seções 3.1, 3.2 e 3.3 do contrato da Eva). A
      # leitura (`::Eva::Ferramentas`) nunca comanda nem grava. A escrita (`comandar_ponto`, `acionar_cena`;
      # minhasuite/issues#330) só com a chave que também tem `command` (no MA, no lugar do `tools:write`) e só cria o
      # item com o cartão (`::Eva::Comandos`): o comando sai no /eva/itens/:id/confirmar.
      class FerramentasController < BaseController
        self.key_actions = { index: "read", executar: "read" }

        SEM_LOCAL = "Você não tem acesso a este local no Minha Automação.".freeze
        SEM_COMANDO = "A chave não tem permissão de comando.".freeze

        def index = render_data(::Eva::Ferramentas.lista(escrita: comando?))

        def executar
          unless params[:conta_id].to_s == current_user.tenant.eva_instalacao_id
            return render_error(:forbidden, "Esta conta não é a desta instalação do Minha Automação.", status: :forbidden)
          end

          site = visible_sites.find_by(id: params[:empresa_id].to_s)
          return render_error(:forbidden, SEM_LOCAL, status: :forbidden) unless site&.role_for(current_user)

          unless (ferramenta = ::Eva::Ferramentas.find(params[:nome]))
            return render_error(:not_found, "Ferramenta não encontrada.", status: :not_found)
          end
          return escrever(site) if ::Eva::Ferramentas.escreve?(ferramenta)

          resultado, link = ::Eva::Ferramentas.new(site, base: base_url).executar(params[:nome], params[:argumentos])
          render_data({ resultado: resultado, link: link }.compact)
        rescue ::Eva::Ferramentas::Invalido => e
          render_error(:validation_failed, e.message, status: :unprocessable_content)
        end

        private

        def comando? = @service_key.scopes.include?("command")

        # Cria o item (ou devolve o mesmo, pela Idempotency-Key) e responde com o cartão; nada é comandado aqui.
        def escrever(site)
          return render_error(:forbidden, SEM_COMANDO, status: :forbidden) unless comando?

          resposta, = ::Eva::Comandos.new(site, key: @service_key, user: current_user, base: base_url)
                                     .preparar(params[:nome], params[:argumentos], idempotency_key: request.headers["Idempotency-Key"])
          render_data(resposta)
        rescue ::Eva::Comandos::Recusa => e
          render json: { error: { code: e.code, message: e.message, **e.extra } }, status: e.status
        end

        # Endereço https da instalação: o do acesso remoto ligado, senão o APP_HOST (nome, não IP; aceita com ou sem
        # https://). Sem nenhum, vai sem link.
        def base_url
          remoto = RemoteAccess.settings(current_user.tenant)
          url = remoto["url"].to_s.strip
          return url.delete_suffix("/") if remoto["enabled"] == true && url.start_with?("https://")

          host = ENV["APP_HOST"].to_s.strip.delete_prefix("https://").delete_prefix("http://").delete_suffix("/")
          "https://#{host}" if host.present? && !host.match?(/\A(localhost|[\d.]+|\[[\h:]+\])(:\d+)?\z/i) # IP da rede de casa não abre de fora
        end
      end
    end
  end
end
