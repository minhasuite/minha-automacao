module Ai
  module Ask
    # Ferramentas só de leitura do "Perguntar à casa" sobre o histórico (issues#135). Cada uma devolve
    # texto curto para o modelo, com as horas no fuso do local:
    #
    #   diario   o Diário (Logbook) numa janela de até DAYS dias atrás, até ITEMS linhas, só as fontes
    #            que o papel vê, nunca as Entradas (HIDDEN: dado pessoal que iria para um provedor externo)
    #   conexao  o mesmo Diário, só conexão (quality) e comandos do ponto buscado: quando caiu e quando voltou
    #   energia  consumo por aparelho (EnergyUse, rollups de hora) contra o período anterior: dia, semana ou
    #            mês correntes, ou um mês fechado de até MONTHS meses atrás contra o mês anterior
    #
    # `scope` (issues#153): o Logbook::Filter do Diário aberto na tela (web ou app). Vira o padrão do
    # `diario` e da `conexao` (janela e filtros) quando a IA não passa outros; a janela padrão é cortada nos
    # últimos DAYS dias dela (`scope_note` diz o corte) e o alcance da consulta vai até o início dela.
    #
    # Nada aqui comanda nem grava. Nada vai para o log.
    class Tools
      DAYS = 30
      ITEMS = 40
      MONTHS = 12
      ENERGY_ROWS = 10
      LINE = 120
      SIMILAR = 5
      HIDDEN = %w[logins security].freeze
      CONNECTION = %w[quality commands].freeze

      attr_reader :site, :role, :now, :zone, :scope

      def initialize(site:, role:, now: Time.current, scope: nil)
        @site = site
        @role = role
        @zone = ActiveSupport::TimeZone[site.timezone] || Time.zone
        @now = now.in_time_zone(@zone)
        @scope = Scope.new(self, scope) if scope
      end

      # Fontes do Diário que vão para a IA: as do papel, menos as Entradas.
      def sources = Logbook.sources_for(role).reject { |s| HIDDEN.include?(s.key) }

      # → texto do resultado (nunca levanta por argumento ruim).
      def run(name, raw_args)
        args = raw_args.is_a?(Hash) ? raw_args : JSON.parse(raw_args.to_s.presence || "{}")
        return "argumentos inválidos (JSON)" unless args.is_a?(Hash)

        args = args.with_indifferent_access
        case name
        when "diario" then diario(args)
        when "conexao" then conexao(args)
        when "energia" then energia(args)
        else "ferramenta desconhecida: use diario, conexao ou energia"
        end
      rescue JSON::ParserError
        "argumentos inválidos (JSON)"
      end

      def catalog
        list = sources.map { |s| "#{s.key} (#{s.label})" }.join(", ")
        <<~TXT.strip
          Agora são #{fmt(now, year: true)} (fuso #{zone.tzinfo.name}). Horas nos argumentos em "AAAA-MM-DDTHH:MM", no fuso do local.
          Ferramentas:
          - diario {"from","to","period","q","area","sources"}: o Diário do local, até #{ITEMS} registros, os mais recentes primeiro. from/to = início e fim (até #{DAYS} dias atrás); sem eles, period "24h", "7d" ou "30d". q = nome do ponto, chave ou aparelho; area = nome da área; sources = lista entre: #{list.presence || 'nenhuma'}.
          - conexao {"q","from","to","period"}: quando o ponto (q, obrigatório) ficou sem sinal ou com erro e quando voltou, com os comandos dele.
          #{scope&.catalog_line}
          - energia {"period"} ou {"month"}: consumo por aparelho contra o período anterior. period "day", "week" ou "month" = o corrente contra o mesmo trecho do anterior; month "AAAA-MM" = um mês fechado (até #{MONTHS} meses atrás) contra o mês anterior. Até #{ENERGY_ROWS} aparelhos de maior variação, os totais e o consumo fora do normal da última hora.
        TXT
      end

      def diario(args, keys: nil)
        allowed = sources.map(&:key)
        screen = scope && args[:filtros].to_s != "false"
        keys ||= args[:sources].present? ? Array(args[:sources]).map(&:to_s) : (scope.keys if screen)
        keys = Array(keys) & allowed
        keys = allowed if keys.empty? && args[:sources].blank? && !(screen && scope.keys)
        return "nenhum registro: o Diário destas fontes não está disponível para quem pergunta" if keys.empty?

        from, to, note = window(args)
        return "janela invertida: from (#{args[:from]}) precisa ser antes de to (#{args[:to]})" if note == :invertida
        return "fora do alcance: o Diário só é consultado nos últimos #{DAYS} dias (desde #{fmt(now - DAYS.days)})" unless from

        q = args[:q].to_s.strip.first(80).presence
        area_id = area(args[:area]) if args[:area].present?
        return "área não encontrada: #{args[:area].to_s.truncate(40)}. Áreas do local: #{site.areas.order(:name).limit(10).pluck(:name).join(', ')}" if args[:area].present? && !area_id

        params = { since: from.iso8601, before: to.iso8601, q: q, area_id: area_id, sources: keys }
        params = scope.params(params, connection: keys == CONNECTION) if screen
        q = params[:q]
        f = Logbook::Filter.new(site: site, role: role, limit: ITEMS, now: now, params: params)
        items, = Logbook.call(f)
        items = items.reject { |i| HIDDEN.include?(i.source) }
        span = "de #{fmt(from)} a #{fmt(to)}#{note}"
        return not_found(q) if items.empty? && q && f.points.none?
        return "nenhum registro #{span}" if items.empty?

        head = "#{items.size} registros #{span}#{" (os #{ITEMS} mais recentes)" if items.size >= ITEMS}:"
        ([ head ] + items.map { |i| line(i) }).join("\n")
      end

      def conexao(args)
        return "informe o ponto em q (nome, chave ou aparelho)" if args[:q].blank? && !(scope&.point? && args[:filtros].to_s != "false")

        diario(args.except(:sources, :area), keys: CONNECTION)
      end

      def energia(args)
        devices = EnergyUse.devices(site)
        return "sem medição: o local não tem medidor de energia nem de potência" if devices.empty?

        out = args[:month].present? ? closed_month(devices, args[:month].to_s) : current(args[:period].to_s)
        return out if out.is_a?(String)

        (out + anomalies).join("\n")
      end

      private

      # [início, fim, nota] no fuso do local, cortado em DAYS dias; nil se a janela toda é mais antiga
      # (nota :invertida quando from vem depois de to dentro do alcance).
      def window(args)
        own = args[:from].present? || args[:to].present? || args[:period].present?
        return [ scope.from, scope.to, (" (a janela da tela, cortada nos últimos #{DAYS} dias)" if scope.cut?) ] if scope && !own

        to = [ parse(args[:to]) || now, now ].min
        from = parse(args[:from]) || (to - Logbook::PERIODS.fetch(args[:period].to_s, 24.hours))
        limit = [ now - DAYS.days, scope&.from ].compact.min
        note = nil
        if from < limit
          from = limit
          note = " (pedido cortado em #{DAYS} dias: o Diário só é consultado até #{fmt(limit)})"
        end
        return [ nil, nil, :invertida ] if to <= from && !note
        return [ nil ] if to <= from

        [ from, to, note ]
      end

      def parse(v)
        return if v.blank?

        zone.parse(v.to_s)
      rescue ArgumentError
        nil
      end

      public

      def fmt(t, year: false) = t.in_time_zone(zone).strftime(year ? "%d/%m/%Y %H:%M" : "%d/%m %H:%M")

      private

      def line(i) = [ fmt(i.at), i.title, i.state, i.detail ].map { |x| x.to_s.squish.presence }.compact.join(" · ").truncate(LINE)

      def area(name)
        like = "%#{ActiveRecord::Base.sanitize_sql_like(name.to_s.strip.first(60))}%"
        site.areas.where("name ILIKE ?", like).order(:name).pick(:id)
      end

      # Ponto que a busca não achou: até SIMILAR nomes parecidos do local (Search::Match, termo a termo).
      def not_found(q)
        terms = Search.norm(q).scan(/[[:alnum:]]+/)
        scored = site.points.includes(:device).filter_map do |p|
          score = terms.sum { |t| Search::Match.score([ t ], p.name, p.device&.name, p.key) || 0 }
          [ Logbook.point_title(p), score ] if score.positive?
        end
        names = scored.sort_by { |name, score| [ -score, name ] }.map(&:first).uniq.first(SIMILAR)
        "ponto não encontrado: \"#{q}\".#{" Nomes parecidos no local: #{names.join('; ')}." if names.any?}"
      end

      # Período corrente pelo EnergyUse.report (já compara com o mesmo trecho do anterior).
      def current(period)
        period = EnergyUse::PERIODS.key?(period) ? period : "month"
        r = EnergyUse.report(site, period: period, now: now)
        rows = r["rows"].map { |x| [ x["name"], x["kwh"], x["cost"], x["prev_kwh"], x["prev_cost"] ] }
        summary("#{period} corrente (#{r['label']}) contra o mesmo trecho do período anterior", rows)
      end

      # Mês fechado (AAAA-MM, até MONTHS meses atrás) contra o mês anterior, pelos rollups de hora.
      def closed_month(devices, month)
        y, m = month.match(/\A(\d{4})-(\d{2})\z/)&.captures&.map(&:to_i)
        from = (zone.local(y, m, 1) if y && m.between?(1, 12))
        start = now.beginning_of_month
        return "mês inválido: use AAAA-MM de um mês fechado, até #{MONTHS} meses atrás (de #{(start - MONTHS.months).strftime('%Y-%m')} a #{(start - 1.month).strftime('%Y-%m')})" unless from && from < start && from >= start - MONTHS.months

        prev = from - 1.month
        tp = EnergyUse.tariff_point(site)
        rows = devices.map do |device, pts|
          meter = EnergyUse.meter(site, pts, now: now, tariff_point: tp)
          kwh, cost = meter.cost_between(from, from + 1.month)
          prev_kwh, prev_cost = meter.cost_between(prev, from)
          [ device.name, kwh, cost, prev_kwh, prev_cost ]
        end
        summary("#{from.strftime('%Y-%m')} contra #{prev.strftime('%Y-%m')}", rows)
      end

      # rows: [nome, kWh, custo|nil, kWh antes, custo antes|nil].
      def summary(title, rows)
        rows = rows.select { |_, kwh, _, prev, _| kwh.to_f.positive? || prev.to_f.positive? }
        return [ "energia, #{title}: nenhum consumo medido" ] if rows.empty?

        priced = rows.any? { |r| r[2] }
        total = rows.sum { |r| r[1].to_f }
        before = rows.sum { |r| r[3].to_f }
        out = [ "energia, #{title}: total #{kwh(total)}#{money(rows.sum { |r| r[2].to_f }) if priced} · antes #{kwh(before)}#{money(rows.sum { |r| r[4].to_f }) if priced} · #{pct(total, before)}" ]
        out << "sem tarifa: responda só em kWh e diga para configurar a tarifa em Energia; não informe valor em R$" unless priced
        out << "aparelhos de maior variação:"
        rows.sort_by { |name, k, _, p, _| [ -(k.to_f - p.to_f).abs, name ] }.first(ENERGY_ROWS).each do |name, k, c, p, pc|
          out << "- #{name}: #{kwh(k)}#{money(c) if priced} · antes #{kwh(p)}#{money(pc) if priced} · #{pct(k, p)}"
        end
        out
      end

      def anomalies
        list = EnergyUse.anomalies(site, now: now)
        return [] if list.empty?

        [ "consumo fora do normal na última hora:" ] + list.map { |a| "- #{a['name']} às #{fmt(a['hour'])}: #{kwh(a['kwh'])} (média da hora #{kwh(a['avg'])})" }
      end

      def kwh(v) = "#{v.to_f.round(2)} kWh"
      def money(v) = " (R$ #{format('%.2f', v.to_f)})"

      def pct(now_v, before)
        d = EnergyUse.delta(now_v, before) or return "sem consumo antes para comparar"
        "#{'+' if d.positive?}#{d}%"
      end
    end
  end
end
