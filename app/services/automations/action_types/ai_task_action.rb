module Automations
  module ActionTypes
    # "Pedir à IA" (Lote 2, `ai_task.generate_data` do HA): pedido em Liquid
    # (pontos, variáveis, gatilho), instruções de sistema, imagens (quadro das
    # câmeras agora, URL ou anexo), saída livre ou estruturada (campos ou JSON
    # schema), temperatura, limite de tokens e provedor/modelo opcionais. Usa a
    # IA da instalação (Ai::Request: chave do usuário, limite mensal, registro
    # de custo). Resposta: {data (texto ou os campos), provider, model, tokens,
    # cost}: `{{ ia.data }}`, `ia.data.anomalia` na expressão. O trace leva só
    # provedor, modelo e tokens, nunca o pedido nem a resposta.
    #
    # "Pular se o quadro for quase igual ao último enviado" (`skip_same`, issues#134; desligado por padrão): com
    # câmeras na ação, compara os quadros com os últimos que foram à IA nesta automação (Ai::FrameDiff). Todos
    # abaixo de `skip_threshold` (% de pixels mudados, padrão 1) = não chama o provedor, não conta no limite,
    # termina "ok" com "pulada: quadro igual (x%)" e registra um AiCall "skipped" (custo e tokens zero). A
    # resposta traz `skipped` (true/false) para a condição seguinte (`ia.skipped`).
    class AiTaskAction < Base
      FIELDS = [
        f("prompt", :prompt, "Pedido (texto com {{ }})", required: true, en: "Request (text with {{ }})", es: "Pedido (texto con {{ }})"),
        f("system", :prompt, "Instruções de sistema (opcional)", en: "System instructions (optional)", es: "Instrucciones del sistema (opcional)"),
        f("cameras", :cameras, "Imagens das câmeras (quadro de agora)", en: "Camera images (current frame)", es: "Imágenes de las cámaras (cuadro actual)"),
        f("image_urls", :template, "Imagens por URL ou anexo (uma por linha)", en: "Images by URL or attachment (one per line)", es: "Imágenes por URL o adjunto (una por línea)"),
        f("output", :ai_output, "Saída estruturada (um campo por linha, nome: texto|número|inteiro|sim/não|lista descrição; ou JSON schema; vazio = texto livre)",
          en: "Structured output (one field per line, name: text|number|integer|yes/no|list description; or JSON schema; empty = free text)",
          es: "Salida estructurada (un campo por línea, nombre: texto|número|entero|sí/no|lista descripción; o JSON schema; vacío = texto libre)"),
        f("temperature", :number, "Temperatura (0 a 2; se o provedor aceitar)", en: "Temperature (0 to 2; if the provider supports it)", es: "Temperatura (0 a 2; si el proveedor lo admite)"),
        f("max_tokens", :number, "Limite de tokens (da resposta)", en: "Token limit (for the response)", es: "Límite de tokens (de la respuesta)"),
        f("skip_same", :bool, "Pular se o quadro for quase igual ao último enviado", en: "Skip if the frame is nearly the same as the last one sent",
          es: "Omitir si el cuadro es casi igual al último enviado"),
        f("skip_threshold", :number, "Limiar do pulo (% de pixels mudados; padrão 1)", en: "Skip threshold (% of changed pixels; default 1)",
          es: "Umbral para omitir (% de píxeles cambiados; predeterminado 1)"),
        f("provider", :select, "Provedor (vazio = o padrão)", en: "Provider (empty = default)", es: "Proveedor (vacío = el predeterminado)", options: -> { Ai.choices }), f("model", :text, "Modelo (vazio = o do provedor)", en: "Model (empty = provider's default)", es: "Modelo (vacío = el del proveedor)")
      ].freeze

      describe key: "ai_task", label: "Pedir à IA", defaults: { "response_variable" => "ia" }, fields: FIELDS
      returns "{data (texto ou os campos), provider, model, tokens, cost, skipped}"
      texts "pt-BR" => { temperature: "temperatura de 0 a 2.", max_tokens: "limite de tokens de 1 a 8000.", skip_threshold: "limiar do pulo de 0,1 a 50 (%)." },
            en: { label: "Ask the AI", returns: "{data (text or the fields), provider, model, tokens, cost, skipped}", temperature: "temperature from 0 to 2.",
                  max_tokens: "token limit from 1 to 8000.", skip_threshold: "skip threshold from 0.1 to 50 (%)." },
            es: { label: "Pedir a la IA", returns: "{data (texto o los campos), provider, model, tokens, cost, skipped}", temperature: "temperatura de 0 a 2.",
                  max_tokens: "límite de tokens de 1 a 8000.", skip_threshold: "umbral para omitir de 0,1 a 50 (%)." }

      def self.rules(node)
        msgs = []
        msgs << text(:temperature) if node["temperature"] && !(node["temperature"].is_a?(::Numeric) && node["temperature"].between?(0, 2))
        msgs << text(:max_tokens) if node["max_tokens"] && !(node["max_tokens"].is_a?(Integer) && node["max_tokens"].between?(1, 8000))
        msgs << text(:skip_threshold) if node["skip_threshold"] && !(node["skip_threshold"].is_a?(::Numeric) && Ai::FrameDiff::THRESHOLD_RANGE.cover?(node["skip_threshold"]))
        msgs
      end

      # Texto antes do pedido (o "Gerar dados por IA" põe o estado dos pontos aqui).
      def self.context(_e, _node) = nil

      def self.call(e, _path, node)
        title = label
        prompt = [ context(e, node), e.ctx.render(node["prompt"], limit: 20_000) ].compact.join("\n\n")
        return [ title, "simulated", "Não chamada (simulação). Pedido de #{prompt.size} caracteres." ] if e.dry_run?

        frames = {}
        images, notes = Ai::Images.collect(e.ctx, node["cameras"], (e.ctx.render(node["image_urls"]) if node["image_urls"]), frames: frames)
        diff = frame_diff(e, node, frames)
        return skipped(e, node, diff) if diff&.same?

        res = Ai::Request.call(tenant: e.ctx.site.tenant, site: e.ctx.site, automation: e.run.automation, source: "automacao",
                               prompt: prompt, system: (e.ctx.render(node["system"], limit: 20_000) if node["system"]), images: images,
                               schema: Ai::Output.schema(node["output"]), provider: node["provider"], model: node["model"],
                               temperature: node["temperature"], max_tokens: node["max_tokens"])
        diff&.store!
        respond(e, node, res.to_h.merge("skipped" => false))
        [ title, "ok", [ "#{Ai.provider(res.provider)&.label} · #{res.model} · #{res.tokens} tokens", ("#{images.size} imagem(ns)" if images.any?), *notes ].compact.join(" · ") ]
      rescue Ai::Client::Error, ArgumentError => ex
        raise Engine::Failure, "IA: #{ex.message}"
      end

      # Só com o pulo ligado e câmera na ação; em sombra a rede de segurança do Ai::Request segura como sempre.
      def self.frame_diff(e, node, frames)
        return unless node["skip_same"] == true && Array(node["cameras"]).any? && !e.shadow?

        Ai::FrameDiff.new(tenant: e.ctx.site.tenant, automation: e.run.automation, cameras: node["cameras"], frames: frames,
                          threshold: node["skip_threshold"])
      end

      # Quadro igual: nada vai ao provedor; fica o AiCall "skipped" (fora do limite) para medir o antes/depois.
      def self.skipped(e, node, diff)
        tenant = e.ctx.site.tenant
        provider = node["provider"].presence || Ai::Budget.for(tenant).default_provider || AiAccount.pick&.provider || "none"
        AiCall.create!(source: "automacao", site: e.ctx.site, automation: e.run.automation, provider: provider, model: node["model"].presence,
                       status: "skipped", input_tokens: 0, output_tokens: 0, cost: 0, duration_ms: 0)
        respond(e, node, { "data" => nil, "provider" => provider, "model" => node["model"].presence, "tokens" => 0, "cost" => 0, "skipped" => true })
        pct = ActiveSupport::NumberHelper.number_to_rounded(diff.change_pct, precision: 1, separator: ",")
        [ label, "ok", "pulada: quadro igual (#{pct}%)" ]
      end
    end
  end
end
