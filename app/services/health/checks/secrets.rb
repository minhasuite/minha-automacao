module Health
  module Checks
    # Cofre de segredos (issues#146; docs/segredos.md): vencido, vazio e sem data viram aviso, senha de fábrica
    # vira erro. Os do servidor (.env) sem data viram um aviso só, com a contagem (senão a Saúde de toda casa nova
    # encheria no primeiro dia). Título e detalhe sem valor; o `fix` leva à troca guiada ou ao fluxo que já existe.
    class Secrets < Check
      describe key: "secrets", label: "Segredos", icon: "lock-closed"
      texts "pt-BR" => { none: "Nenhum segredo vencido, vazio ou de fábrica", undated: "Servidor: %{n} segredo(s) sem data de troca",
                         undated_detail: "Marque em Configurações → Segredos quando trocou cada um.", item: "%{name} (%{owner})",
                         expired: "Mais velho que o prazo de %{days} dias", empty: "Sem valor", factory: "Usuário e senha de fábrica",
                         open: "Abrir Segredos" },
            en: { label: "Secrets", none: "No expired, empty or factory-default secrets", undated: "Server: %{n} secret(s) without a change date",
                  undated_detail: "Mark in Settings → Secrets when each one was changed.", item: "%{name} (%{owner})",
                  expired: "Older than the %{days}-day limit", empty: "No value", factory: "Factory-default user and password",
                  open: "Open Secrets" },
            es: { label: "Secretos", none: "Ningún secreto vencido, vacío o de fábrica", undated: "Servidor: %{n} secreto(s) sin fecha de cambio",
                  undated_detail: "Marca en Configuración → Secretos cuándo cambiaste cada uno.", item: "%{name} (%{owner})",
                  expired: "Más antiguo que el plazo de %{days} días", empty: "Sin valor", factory: "Usuario y contraseña de fábrica",
                  open: "Abrir Secretos" }

      def self.items(tenant)
        entries = ::Secrets.inventory(tenant).select(&:problem?)
        page = { label: text(:open), url: Rails.application.routes.url_helpers.settings_secrets_path }
        undated, rest = entries.partition { |e| e.status == "undated" && e.source == "server" }
        list = rest.map do |e|
          detail = e.status == "expired" ? text(:expired, days: ::Secrets.max_age_days(tenant)) : text(e.status.to_sym)
          item(key: e.key, status: e.status == "factory" ? "error" : "warn", title: text(:item, name: e.name, owner: e.owner),
               detail: detail, fix: e.action || page)
        end
        list << item(key: "server:undated", status: "warn", title: text(:undated, n: undated.size), detail: text(:undated_detail), fix: page) if undated.any?
        list.empty? ? [ item(key: "none", status: "ok", title: text(:none)) ] : list
      end
    end
  end
end
