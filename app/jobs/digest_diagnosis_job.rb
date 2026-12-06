# Diagnóstico com IA do resumo diário (issues#137): uma vez por dia, de madrugada (config/recurring.yml), uma
# chamada por local nas instalações que ligaram em Configurações → IA. Ver Notifications::DailyDiagnosis.
class DigestDiagnosisJob < ApplicationJob
  include SlowJob

  def perform = Notifications::DailyDiagnosis.run_all
end
