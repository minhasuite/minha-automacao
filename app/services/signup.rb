# Criar instalação nova pela tela de cadastro, pela API ou por um Google sem conta (docs/seguranca.md, S1).
# Cada servidor é de uma casa ou empresa: depois que existe alguém, quem chega pelo túnel só entra por
# convite. Sem isso, um estranho criava outra instalação no servidor do cliente e, dono dela, chegava aos
# aplicativos (supervisor com o socket do Docker). `OPEN_SIGNUP=true` reabre (instância de teste; a
# demonstração da VPS sobe fechada, S10).
module Signup
  Closed = Class.new(StandardError)

  module_function

  def open? = Onboarding.fresh_install? || ActiveModel::Type::Boolean.new.cast(ENV["OPEN_SIGNUP"].presence) == true

  def ensure_open! = open? || raise(Closed)
end
