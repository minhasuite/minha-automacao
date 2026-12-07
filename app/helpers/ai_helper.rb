module AiHelper
  # Custo estimado em dólar (os provedores cobram em US$): 4 casas abaixo de 1.
  def usd(value)
    v = value.to_f
    number_to_currency(v, unit: "US$", separator: ",", delimiter: ".", precision: v.positive? && v < 1 ? 4 : 2)
  end

  # Marca do selo "Sugerido pela IA" no de-para do kit (issues#151): ids ordenados, para a ordem dos
  # checkboxes de um papel `points` não apagar o selo ao refazer o plano.
  def ai_mark(value) = Array(value).map(&:to_s).compact_blank.sort.join(",")
end
