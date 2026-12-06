module Notifications
  module Digest
    # "Diagnóstico" (issues#137): as leituras de padrão que a IA escreveu de madrugada (Notifications::DailyDiagnosis,
    # DigestDiagnosisJob). Só lê o guardado: a leitura mais nova de cada local com data de hoje ou de ontem no fuso
    # da instalação; mais velha não aparece. Desligado em Configurações → IA, a parte some. Fica no fim de SECTIONS
    # para não tirar fatos do corpo do push (as 6 primeiras linhas).
    class Diagnosis < Section
      describe key: "diagnosis", icon: "light-bulb"

      def self.lines(user, sites, range)
        tenant = ActsAsTenant.current_tenant || user.tenant
        return [] if sites.empty? || !DailyDiagnosis.enabled?(tenant)

        today = range.end.in_time_zone(Notifications.zone(tenant)).to_date
        rows = DigestDiagnosis.where(site_id: sites.map(&:id), date: (today - 1)..today).order(date: :desc).group_by(&:site_id)
        prefix = sites.size > 1
        sites.flat_map do |site|
          texts = rows[site.id]&.first&.texts.to_a
          prefix ? texts.map { |t| I18n.t("notifications.digest.diagnosis_site", site: site.name, text: t) } : texts
        end
      end
    end
  end
end
