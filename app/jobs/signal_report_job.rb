# Rotina diária de aparelhos sem sinal (SignalReport): a cada 10 min confere,
# no fuso de cada instalação, se já é hora do reparo (07:30) e do relatório (08:00).
class SignalReportJob < ApplicationJob
  queue_as :default
  # Um por vez: o reparo de uma instalação pode levar minutos (reconexão aparelho a aparelho).
  limits_concurrency key: "signal_report", duration: 30.minutes if respond_to?(:limits_concurrency)

  def perform = SignalReport.tick
end
