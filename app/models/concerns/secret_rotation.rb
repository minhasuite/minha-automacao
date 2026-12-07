# Cofre de segredos (issues#146): grava em `secret_rotated_at` a hora em que o segredo declarado mudou, venha a
# mudança de onde vier (troca guiada, Reconfigurar, varredura que atualiza a local_key, edição do aparelho). Só a
# mudança do segredo mexe na coluna; nula = a idade conta da criação (`Secrets.age_from`).
module SecretRotation
  extend ActiveSupport::Concern

  class_methods do
    def secret_attribute(name)
      before_save -> { self.secret_rotated_at = Time.current if persisted? && will_save_change_to_attribute?(name) }
    end
  end
end
