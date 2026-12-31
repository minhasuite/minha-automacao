# Contagem de entradas da loja pela câmera (minhasuite/issues#325), para a integração "Meu Gestor · Movimento da loja".
# O técnico escolhe na integração os pontos que contam (`settings["point_ids"]`):
#   line    — evento ONVIF de cruzamento de linha (o melhor: só conta quem passa);
#   person  — detecção de pessoa (ONVIF "person" ou o "Pessoa · <câmera>" do DVR, address.dvr_event "person");
#   counter — helper Contador (conta o incremento: outra automação ou um sensor de feixe que soma);
#   motion  — movimento comum: pode, mas a contagem fica inflada (a tela avisa).
# Cada subida falso → verdadeiro conta 1; no contador, conta o que subiu (decremento e zerar não contam). Valor que
# volta junto com a conexão (qualidade anterior diferente de good) não conta, a mesma regra do Automations.on_change.
# A conta vai para FootTrafficHour (banco, por integração e hora do fuso do local), nunca só em memória. Nenhuma
# imagem, rosto nem identificador de pessoa sai daqui: só o número por hora.
module FootTraffic
  KINDS = %w[line person counter motion].freeze
  # Evento ONVIF que não é gente (veículo, bicho, som...) não serve nem como movimento.
  NOT_PEOPLE = %w[vehicle pet sound tamper input relay].freeze

  module_function

  # Tipo de contagem do ponto, ou nil se ele não serve.
  def kind(point)
    return "counter" if point.helper == "counter"
    return unless point.bool? && point.capability == "motion"

    address = point.address.to_h
    return "line" if address["onvif"] == "line"
    return "person" if address["onvif"] == "person" || address["dvr_event"] == "person"
    return if NOT_PEOPLE.include?(address["onvif"]) || address["dvr_event"] == "vehicle"

    "motion"
  end

  # Pontos do local que podem contar, com o tipo: [[ponto, tipo], ...], os melhores primeiro.
  def candidates(site)
    points = site.points.includes(:device).where("points.helper = 'counter' OR (points.data_type = 'bool' AND points.capability = 'motion')")
    points.filter_map { |p| (k = kind(p)) && [ p, k ] }.sort_by { |p, k| [ KINDS.index(k), p.device&.name.to_s, p.name.to_s ] }
  end

  # Valor novo de um ponto (Automations.primitives, só com `fresh`): soma na hora das integrações que escolheram o ponto.
  def record(point, value_was, at: Time.current)
    return unless kind(point)

    count = increment(point, value_was)
    return unless count.positive?

    integrations = Integration.where(site_id: point.site_id, driver: Integrations::MeuGestorTrafficPlugin.driver)
                              .where("settings -> 'point_ids' @> ?::jsonb", [ point.id ].to_json)
    integrations.each { |i| FootTrafficHour.add!(i, hour_of(point.site, at), count) }
  end

  def increment(point, value_was)
    if point.helper == "counter"
      value_was.nil? ? 0 : [ point.value.to_i - value_was.to_i, 0 ].max
    else
      on?(point.value) && !on?(value_was) ? 1 : 0
    end
  end

  def on?(value) = ActiveModel::Type::Boolean.new.cast(value) == true

  def zone(site) = ActiveSupport::TimeZone[site.timezone.to_s] || Time.zone

  # Começo da hora cheia no fuso do local.
  def hour_of(site, at) = at.in_time_zone(zone(site)).beginning_of_hour
end
