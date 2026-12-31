# Controle remoto genérico (Pacote 1): ponto de capacidade `remote` com os
# códigos aprendidos em `address.codes` ({nome do botão → código}). O
# transporte (Broadlink, IR da Tuya, qualquer outro) só sabe mandar e aprender
# um código; guardar, apagar e virar botão/comando é daqui. Transporte novo =
# driver com `send_code(point, code)` e `learn(point)` (devolve o código ou
# levanta erro) que chama `Remotes.execute(self, point, command, value)`.
module Remotes
  class Error < StandardError; end

  NO_CODE = "Nenhum código recebido. Aponte o controle e tente de novo.".freeze

  module_function

  # Nome "ar-ir:<aparelho>:<chave>" (issues#415): o assistente de aprender o ar IR. O código aprendido vai para o
  # aparelho de ar (IrClimate::Learn), não vira botão deste controle, e o "último" do controle não muda.
  def execute(transport, point, command, name)
    ar = IrClimate::Learn.parse_name(name).present?
    case command # comandos da capacidade, não tipos de aparelho
    when "send" then transport.send_code(point, ar ? IrClimate::Learn.send_code(point, name) : point.address.dig("codes", name))
    when "learn"
      code = transport.learn(point) || raise(Error, NO_CODE)
      IrClimate::Learn.capture(point, name, code) || store!(point, name, code)
    when "forget" then store!(point, name, nil)
    end
    point.report!(value(point, ar ? (point.value.to_h["last"] if point.value.is_a?(Hash)) : name))
  end

  def store!(point, name, code)
    codes = (point.address["codes"].is_a?(Hash) ? point.address["codes"] : {}).merge(name => code).compact
    point.update_columns(address: point.address.merge("codes" => codes))
  end

  def value(point, last) = { "buttons" => Points::Command.remote_buttons(point).size, "last" => last }
end
