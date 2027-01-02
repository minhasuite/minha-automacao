# As ferramentas de escrita da Minha Eva (minhasuite/issues#330; contrato em minha-eva/docs/INTEGRACAO.md, seção 3.3):
# `comandar_ponto` e `acionar_cena`. Chamar a ferramenta (`preparar`) NÃO comanda: cria o EvaItem e devolve o cartão.
# O comando sai no `confirmar`, pelo mesmo serviço da tela (Points::Command, Scene#activate!), com o dono da chave como
# autor e a origem "eva" no histórico.
#
# O bloqueio fica aqui, no servidor, e não no prompt (`bloqueado?`): portão, fechadura, sirene e alarme (o `fora?` da
# leitura), todo ponto que não é de risco normal, os pontos dos aparelhos virtuais Automações, Scripts e Helpers (fora o
# switch_as_x que não é dessas classes) e a cena que toca em algum deles. Resposta: "Isso só pelo Minha Automação.".
#
# Nada daqui vai para log (E14): nomes, valores e o título só saem na resposta à Eva; o item guarda ids e o cartão, e o
# `erro` é só um código.
module Eva
  class Comandos
    BLOQUEADO = "Isso só pelo Minha Automação.".freeze
    ACOES = { "ligar" => "on", "desligar" => "off", "alternar" => "toggle", "ajustar" => "set" }.freeze
    VERBOS = { "ligar" => "Ligar", "desligar" => "Desligar", "alternar" => "Alternar", "ajustar" => "Ajustar" }.freeze
    # ligar/desligar/alternar = onoff; ajustar = brilho, temperatura (setpoint) e cor. Fora: script, automação, mídia,
    # aspirador, câmera, botão (press) e opções (enum).
    CAPACIDADES = { "on" => %w[onoff], "off" => %w[onoff], "toggle" => %w[onoff], "set" => %w[dimmer setpoint color] }.freeze
    MAX_PONTOS = 10
    MAX_OPCOES = 5
    VIRTUAIS = [ AutomationPoints::DEVICE_ID, Scripts::DEVICE_ID ].freeze

    # Recusa com o código e o status do contrato (o controller repassa).
    class Recusa < StandardError
      attr_reader :code, :status, :extra

      def initialize(code, message, status: :unprocessable_content, **extra)
        @code = code
        @status = status
        @extra = extra
        super(message)
      end
    end

    def self.invalido(message) = Recusa.new(:validation_failed, message)

    # site: o local da chave; key: a ServiceApiKey (o item é dela); user: o dono da chave (o autor).
    def initialize(site, key:, user:, base: nil)
      @site = site
      @key = key
      @user = user
      @base = base
      @leitura = Ferramentas.new(site, base: base)
      @query = Points::Query.new(site)
    end

    # => [resposta da ferramenta (seção 3.3), novo?]. A mesma Idempotency-Key da mesma chave devolve o mesmo item.
    def preparar(nome, argumentos, idempotency_key: nil)
      idem = idempotency_key.to_s.strip.first(200).presence
      if idem && (existente = EvaItem.find_by(service_api_key_id: @key.id, idempotency_key: idem))
        return [ resposta(existente), false ]
      end

      args = @leitura.argumentos(nome, argumentos)
      montado = nome.to_s == "acionar_cena" ? montar_cena(args) : montar_ponto(args)
      pode_comandar!(montado[:risco])
      teto!
      item = EvaItem.create!(site: @site, user: @user, service_api_key: @key, idempotency_key: idem, kind: montado[:kind],
                             payload: montado[:payload], versao: montado[:versao], expira_em: EvaItem::VALIDADE.from_now,
                             cartao: montado[:cartao].merge(link: montado[:link]))
      [ resposta(item), true ]
    rescue Ferramentas::Invalido => e
      raise self.class.invalido(e.message)
    rescue ActiveRecord::RecordNotUnique
      [ resposta(EvaItem.find_by!(service_api_key_id: @key.id, idempotency_key: idem)), false ]
    end

    # A resposta da ferramenta de escrita: {pendente, item_id, resumo, link, cartao}.
    def resposta(item)
      guardado = item.cartao.to_h
      cartao = guardado.except("link").merge("item_id" => item.id, "porque" => nil, "expira_em" => item.expira_em.iso8601,
                                             "editar_url" => nil, "versao" => item.versao)
      { pendente: true, item_id: item.id, resumo: cartao["titulo"], link: guardado["link"], cartao: cartao }
    end

    # Confirmar (o item já travado pelo controller): confere validade, cadastro, bloqueio, papel e sinal e só então
    # comanda. => { item_id, estado, mensagem, criado_id }.
    def confirmar(item, versao)
      ja_resolvido!(item)
      vencido!(item) if item.expirado?
      alvo = carregar(item)
      vencido!(item, "O aparelho ou a cena não existe mais no Minha Automação.") unless alvo
      if bloqueado_agora?(item, alvo)
        item.vencer!(erro: "bloqueado")
        raise Recusa.new(:item_expirado, BLOQUEADO, status: :gone)
      end
      if versao.to_s != item.versao || versao_de(item.payload, alvo) != item.versao
        item.resolver!("falhou", erro: "dado_mudou")
        raise Recusa.new(:dado_mudou, "O aparelho ou a cena mudou no Minha Automação desde o pedido.", status: :conflict)
      end
      unless SiteMembership.allowed?(role = @site.role_for(@user), :command, risk: risco(item, alvo)) && role != "viewer"
        item.resolver!("falhou", erro: "sem_permissao")
        raise Recusa.new(:sem_permissao, "Seu papel neste local não comanda isso no Minha Automação.", status: :forbidden)
      end

      criado_id = executar!(item, alvo)
      { item_id: item.id, estado: "confirmado", mensagem: "Enviado: #{curto(item)}.", criado_id: criado_id }
    end

    def recusar(item, motivo)
      ja_resolvido!(item)
      vencido!(item) if item.expirado?
      item.update!(estado: "cancelado", resolvido_em: Time.current, motivo: motivo.to_s.squish.first(100).presence)
      { item_id: item.id, estado: "cancelado" }
    end

    def consultar(item)
      item.vencer! if item.expirado?
      { item_id: item.id, estado: item.estado, expira_em: item.expira_em.iso8601, resolvido_em: item.resolvido_em&.iso8601 }
    end

    def bloqueado?(p)
      return true if @leitura.fora?(p) || p.risk != "normal" || p.capability.in?(%w[script gate])

      externo = p.device&.external_id.to_s
      return true if AutomationPoints.automation?(p) || VIRTUAIS.include?(externo) || externo.start_with?("system:")

      (p.helper.present? || externo == HelperTypes::DEVICE_ID) && p.helper != "switch_as_x"
    end

    private

    # --- comandar_ponto ------------------------------------------------------------------------------------------

    def montar_ponto(args)
      acao = args["acao"].presence or raise self.class.invalido("Diga a ação: ligar, desligar, alternar ou ajustar.")
      nome = args["nome"]
      area = args["area"]
      raise self.class.invalido("Diga o nome do aparelho ou a área.") if nome.blank? && area.blank?

      comando = ACOES.fetch(acao)
      valor = args["valor"]
      raise self.class.invalido("Diga o valor para ajustar.") if comando == "set" && valor.blank?

      achados = candidatos(area)
      achados = achados.select { |p| casa?(p, nome) } if nome.present?
      pontos = nome.blank? && comando.in?(%w[on off]) ? luzes_da_area(achados, comando, area) : um_ponto(achados, comando, valor, nome, area)
      novos = pontos.map { |p| novo_valor!(p, comando, valor) }
      payload = { "ponto_ids" => pontos.map(&:id), "comando" => comando, "valor" => (novos.first if comando == "set") }
      { kind: "ponto", payload: payload, versao: versao_de(payload, pontos), risco: Scene.max_risk(pontos.map(&:risk)),
        cartao: cartao_pontos(acao, pontos, novos, area), link: pontos.one? ? url("/pontos/#{pontos.first.id}") : url("/locais/#{@site.id}") }
    end

    def candidatos(area)
      lista = @query.call(area.present? ? { "area" => area } : {})
      raise self.class.invalido("Não achei a área #{Sensitive.scrub(area)} neste local.") if area.present? && lista.empty?

      lista
    rescue ::ArgumentError
      raise self.class.invalido("Filtro inválido.")
    end

    # "Apaga as luzes do salão": as luzes da área (até 10); as bloqueadas somem caladas.
    def luzes_da_area(achados, comando, area)
      luzes = achados.select { |p| p.capability == "onoff" && @leitura.luz?(p) }
      livres = luzes.reject { |p| bloqueado?(p) }.select { |p| aceita?(p, comando) }
      raise self.class.invalido(BLOQUEADO) if livres.empty? && luzes.any?
      raise self.class.invalido("Não achei luz em #{Sensitive.scrub(area)}.") if livres.empty?
      if livres.size > MAX_PONTOS
        raise self.class.invalido("São #{livres.size} luzes em #{Sensitive.scrub(area)}: peça até #{MAX_PONTOS} por vez, pelo nome.")
      end

      livres.sort_by { |p| titulo(p).downcase }
    end

    def um_ponto(achados, comando, valor, nome, area)
      raise self.class.invalido("Não achei #{Sensitive.scrub(nome.presence || area)} neste local.") if achados.empty?

      livres = achados.reject { |p| bloqueado?(p) }
      raise self.class.invalido(BLOQUEADO) if livres.empty?

      servem = livres.select { |p| CAPACIDADES.fetch(comando).include?(p.capability) }
      raise self.class.invalido("Esse aparelho não aceita #{comando == 'set' ? 'ajuste' : 'ligar e desligar'} pela Eva.") if servem.empty?

      exatos = nome.present? ? servem.select { |p| exato?(p, nome) } : []
      servem = exatos if exatos.any?
      if servem.size > 1
        opcoes = servem.map { |p| Sensitive.scrub(titulo(p)) }
        opcoes = servem.map { |p| rotulo(p) } if opcoes.uniq.size < opcoes.size # nomes iguais: com o aparelho
        opcoes = opcoes.uniq.first(MAX_OPCOES)
        raise Recusa.new(:validation_failed, "Achei mais de um: #{opcoes.join('; ')}. Qual deles?", opcoes: opcoes)
      end

      servem
    end

    def aceita?(p, comando)
      Points::Command.new(p, comando, nil).new_value
      true
    rescue Points::Command::Error
      false
    end

    # O valor que o ponto passa a ter, validado pelo próprio Points::Command (faixa, cor, aparelho desativado, driver).
    def novo_valor!(p, comando, valor)
      Points::Command.new(p, comando, comando == "set" ? valor : nil).new_value
    rescue Points::Command::Error => e
      raise self.class.invalido(Sensitive.scrub(e.message))
    end

    def casa?(p, nome)
      n = nome.downcase
      [ p.name, p.device&.name, titulo(p), rotulo(p) ].compact.any? { |t| t.downcase.include?(n) }
    end

    def exato?(p, nome) = [ p.name, titulo(p), rotulo(p) ].any? { |t| t.to_s.casecmp?(nome.to_s.strip) }

    def cartao_pontos(acao, pontos, novos, area)
      campos = pontos.each_with_index.map do |p, i|
        { rotulo: Sensitive.scrub([ titulo(p), area_de(p) ].compact.uniq.join(" · ")), antes: valor_texto(p), depois: valor_texto(p, novos[i]) }
      end
      alvo = if pontos.one?
               Sensitive.scrub(titulo(pontos.first))
      else
               "#{pontos.size} luzes#{" de #{Sensitive.scrub(area_de(pontos.first) || area)}" if area.present?}"
      end
      acao_texto = "#{VERBOS.fetch(acao)} #{alvo}"
      acao_texto += " para #{campos.first[:depois]}" if acao == "ajustar"
      { titulo: "#{acao_texto} — #{Sensitive.scrub(@site.name)}", campos: campos }.deep_stringify_keys
    end

    # --- acionar_cena --------------------------------------------------------------------------------------------

    def montar_cena(args)
      nome = args["nome"].to_s.strip
      raise self.class.invalido("Diga o nome da cena.") if nome.empty?

      cenas = @site.scenes.to_a.select { |c| c.name.downcase.include?(nome.downcase) }
      exatas = cenas.select { |c| c.name.casecmp?(nome) }
      cenas = exatas if exatas.any?
      raise self.class.invalido("Não achei a cena #{Sensitive.scrub(nome)} neste local.") if cenas.empty?
      if cenas.size > 1
        opcoes = cenas.map { |c| Sensitive.scrub(c.name) }.first(MAX_OPCOES)
        raise Recusa.new(:validation_failed, "Achei mais de uma cena: #{opcoes.join('; ')}. Qual delas?", opcoes: opcoes)
      end

      cena = cenas.first
      raise self.class.invalido(BLOQUEADO) if cena_bloqueada?(cena)

      payload = { "cena_id" => cena.id }
      { kind: "cena", payload: payload, versao: versao_de(payload, cena), risco: cena.risk, link: url("/locais/#{@site.id}/cenas"),
        cartao: { "titulo" => "Acionar cena #{Sensitive.scrub(cena.name)} — #{Sensitive.scrub(@site.name)}",
                  "campos" => [ { "rotulo" => "Cena", "antes" => nil, "depois" => Sensitive.scrub(cena.name) },
                                { "rotulo" => "Aparelhos", "antes" => nil, "depois" => cena.items.size.to_s } ] } }
    end

    # Risco da cena (o maior dos pontos) fora do normal, ou um ponto dela bloqueado (portão, script, automação…).
    def cena_bloqueada?(cena) = cena.risk != "normal" || cena.points.values.any? { |p| bloqueado?(p) }

    # --- confirmar -----------------------------------------------------------------------------------------------

    # Os pontos (todos ainda existem) ou a cena do item; nil se algum saiu.
    def carregar(item)
      if item.kind == "cena"
        @site.scenes.find_by(id: item.payload["cena_id"])
      else
        ids = Array(item.payload["ponto_ids"])
        pontos = @site.points.includes(:device).where(id: ids).index_by(&:id)
        ids.map { |id| pontos[id] }.then { |l| l.all? ? l : nil }
      end
    end

    def bloqueado_agora?(item, alvo) = item.kind == "cena" ? cena_bloqueada?(alvo) : alvo.any? { |p| bloqueado?(p) }
    def risco(item, alvo) = item.kind == "cena" ? alvo.risk : Scene.max_risk(alvo.map(&:risk))

    def executar!(item, alvo)
      item.kind == "cena" ? executar_cena!(item, alvo) : executar_pontos!(item, alvo)
    end

    def executar_pontos!(item, pontos)
      comando = item.payload["comando"]
      valor = item.payload["valor"]
      sem_envio!(item, :sem_sinal) if pontos.any? { |p| p.quality == "unavailable" }
      sem_envio!(item, :sombra) if Shadow.site?(@site)
      begin
        pontos.each { |p| Points::Command.new(p, comando, valor).new_value } # valida todos antes de mandar o primeiro
      rescue Points::Command::Error => e
        sem_envio!(item, e.code, Sensitive.scrub(e.message))
      end

      comandos = []
      pontos.each do |p|
        comandos << Points::Command.call(p, comando, valor, source: "eva", user: @user)
      rescue Points::Command::Error => e
        sem_envio!(item, e.code, Sensitive.scrub(e.message)) if comandos.empty? # nada saiu ainda: falhou por inteiro
      end
      item.resolver!("confirmado", command_ids: comandos.compact.map(&:id))
      comandos.compact.first&.id
    end

    def executar_cena!(item, cena)
      sem_envio!(item, :sem_sinal) if cena.points.values.any? { |p| p.quality == "unavailable" }
      sem_envio!(item, :sombra) if Shadow.active?(cena)
      por_id = cena.points
      begin
        cena.items.each do |i| # valida todos antes de acionar: o activate! engole o erro de cada ponto
          ponto = por_id[i["point_id"]] or vencido!(item)
          Points::Command.new(ponto, i["command"], i["value"]).new_value
        end
      rescue Points::Command::Error => e
        sem_envio!(item, e.code, Sensitive.scrub(e.message))
      end

      comandos, = cena.activate!(source: "eva", user: @user)
      item.resolver!("confirmado", command_ids: comandos.map(&:id))
      cena.id
    end

    MOTIVOS = { sem_sinal: "O aparelho está sem sinal agora", sombra: "O local está em modo sombra e não envia comandos" }.freeze

    def sem_envio!(item, code, mensagem = nil)
      item.resolver!("falhou", erro: code.to_s.first(40))
      raise Recusa.new(:execucao_falhou, "#{(mensagem || MOTIVOS.fetch(code)).delete_suffix('.')}. Nada foi feito.")
    end

    def ja_resolvido!(item)
      return if item.pendente?

      raise Recusa.new(:ja_resolvido, "Esse pedido já foi resolvido.", status: :conflict, estado: item.estado)
    end

    def vencido!(item, mensagem = "Esse pedido venceu.")
      item.vencer! if item.pendente?
      raise Recusa.new(:item_expirado, mensagem, status: :gone)
    end

    # --- comum ---------------------------------------------------------------------------------------------------

    # Teto de pendentes por local (os vencidos viram vencido antes de contar).
    def teto!
      agora = Time.current
      @site.eva_items.pendentes.where(expira_em: ..agora).update_all(estado: "vencido", resolvido_em: agora, updated_at: agora) # rubocop:disable Rails/SkipsModelValidations
      return if @site.eva_items.pendentes.count < EvaItem::TETO_PENDENTES

      raise Recusa.new(:too_many_pending, "Já há #{EvaItem::TETO_PENDENTES} pedidos esperando confirmação neste local. " \
                                          "Confirme ou cancele algum antes.")
    end

    # Quem não comanda no local (inclusive Leitor) não monta o pedido.
    def pode_comandar!(risco)
      role = @site.role_for(@user)
      return if role && role != "viewer" && SiteMembership.allowed?(role, :command, risk: risco)

      raise Recusa.new(:sem_permissao, "Seu papel neste local não comanda isso no Minha Automação.", status: :forbidden)
    end

    # SHA-256 do payload e do cadastro que importa (nome, risco, capacidade, área, classe; da cena, a definição e o
    # risco). Nunca o valor nem o updated_at, que mudam a cada leitura.
    def versao_de(payload, alvo)
      cadastro = if alvo.is_a?(Scene)
                   [ alvo.id, alvo.name, alvo.items, alvo.risk, alvo.points.values.sort_by(&:id).map { |p| cadastro_ponto(p) } ]
      else
                   alvo.map { |p| cadastro_ponto(p) }
      end
      Digest::SHA256.hexdigest([ canonico(payload), cadastro ].to_json)
    end

    # O jsonb reordena as chaves: a versão é calculada com elas em ordem.
    def canonico(valor)
      case valor
      when Hash then valor.stringify_keys.sort.map { |k, v| [ k, canonico(v) ] }
      when Array then valor.map { |v| canonico(v) }
      else valor
      end
    end

    def cadastro_ponto(p) = [ p.id, p.name, p.device&.name, p.risk, p.capability, p.effective_area_id, p.device_class, p.helper ]

    def titulo(p) = p.display_names.first.to_s
    def rotulo(p) = Sensitive.scrub(p.display_names.compact.join(" · "))
    def area_de(p) = @query.area_names[p.effective_area_id]

    # O texto do valor do servidor; com `novo`, o texto que o ponto terá (sem gravar nada).
    def valor_texto(p, novo = :atual)
      return Sensitive.scrub(helpers.point_value_text(p)) if novo == :atual

      antigo = p.value
      p.value = novo
      Sensitive.scrub(helpers.point_value_text(p))
    ensure
      p.value = antigo unless novo == :atual
    end

    def curto(item) = item.cartao["titulo"].to_s.rpartition(" — ").first.presence || item.cartao["titulo"].to_s
    def url(path) = @base && "#{@base}#{path}"
    def helpers = ApplicationController.helpers
  end
end
