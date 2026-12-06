# Cofre de segredos (issues#146): idade do segredo em dias, sem data nem hora (a tabela compara idades).
module SecretsHelper
  def secret_age(from, now = Time.current)
    return "—" unless from

    days = ((now - from) / 1.day).floor
    days < 1 ? t("secrets.age.today") : t("secrets.age.days", n: days)
  end
end
