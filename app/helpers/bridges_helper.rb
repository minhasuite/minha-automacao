# Pontes de exposição (integ): quem aceita cada tipo (Bridges::Base#ecosystems), em texto.
module BridgesHelper
  def bridge_ecosystem_name(key) = t("matter_bridge.ecosystems.#{key}")

  # "Alexa, Google, Apple" ou "Apple · Alexa e Google a confirmar"; vazio se a ponte não marca.
  def bridge_ecosystems_text(bridge, type)
    eco = bridge.ecosystems(type)
    return if bridge::TYPES.dig(type, :ecosystems).nil?

    yes = eco.select { |_k, v| v == true }.keys.map { |k| bridge_ecosystem_name(k) }
    unsure = eco.select { |_k, v| v.nil? }.keys.map { |k| bridge_ecosystem_name(k) }
    [ yes.to_sentence.presence, (t("matter_bridge.ecosystems.unsure", names: unsure.to_sentence) if unsure.any?) ].compact.join(" · ")
  end
end
