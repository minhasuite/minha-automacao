# Manutenção diária do histórico: cria a partição do mês seguinte, apaga as
# partições velhas, as leituras além do `retention_days` de cada ponto e os
# comandos/eventos com mais de um ano, as execuções de automação velhas e os
# quadros de câmera dos avisos vencidos e os cartões de comando da Minha Eva resolvidos há 30 dias.
class ReadingsMaintenanceJob < ApplicationJob
  include SlowJob

  def perform(now = Time.current)
    Reading.ensure_partitions!(now)
    Reading.drop_old_partitions!(now)
    ActsAsTenant.without_tenant do
      Point.where.not(retention_days: nil).find_each do |p|
        Reading.where(point_id: p.id, at: ...(now - p.retention_days.days)).delete_all
        ReadingRollup.where(point_id: p.id, bucket: "1h", starts_at: ...(now - p.retention_days.days)).delete_all
      end
      Command.where(created_at: ...(now - Command::RETENTION_DAYS.days)).delete_all
      Event.where(at: ...(now - Event::RETENTION_DAYS.days)).delete_all
    end
    AutomationRun.prune!(now)
    Notification.purge_old_images!(now)
    Dataset.purge_old! # retenção dos conjuntos de dados (Lote 2)
    EvaItem.podar!(now) # cartões da Minha Eva: vence os pendentes e apaga o resolvido há 30 dias (issues#330)
  end
end
