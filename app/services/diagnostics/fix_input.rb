module Diagnostics
  # Objeto do formulário de um reparo `:form`: só leva o erro do campo para o
  # FormBuilder da gem (mensagem inline, `.is-invalid`, `aria-invalid`).
  class FixInput
    include ActiveModel::Model

    def self.model_name = ActiveModel::Name.new(self, nil, "FixInput")

    # `error` = o `@fix_error` do controller ({field:, message:}) ou nil.
    def initialize(error = nil)
      super()
      errors.add(error[:field].to_sym, error[:message]) if error
    end
  end
end
