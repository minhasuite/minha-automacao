# Diagnóstico com IA do resumo diário (issues#137; docs/push.md, "Resumo diário"): até 3 leituras de padrão de um
# local num dia, geradas pelo DigestDiagnosisJob (Notifications::DailyDiagnosis). `readings` =
# [{"text", "subject_type" (point|device|server), "subject_id", "confidence"}]; `locale` = idioma em que a IA
# escreveu. Uma linha por local e data (o job regrava o dia); some depois de RETENTION_DAYS.
class DigestDiagnosis < ApplicationRecord
  acts_as_tenant :tenant

  RETENTION_DAYS = 30

  belongs_to :site

  validates :date, presence: true, uniqueness: { scope: :site_id }

  def texts = Array(readings).filter_map { |r| r["text"].presence if r.is_a?(Hash) }
end
