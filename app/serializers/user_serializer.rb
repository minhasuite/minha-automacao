class UserSerializer < ApplicationSerializer
  attributes :id, :name, :email, :role
  attribute(:role_label, &:role_label)
  attribute(:company) { |u| { id: u.tenant_id, name: u.tenant.trade_name.presence || u.tenant.name } }
  attribute(:has_password) { |u| u.password_digest.present? }
  attribute(:google_linked) { |u| u.google_uid.present? }
  attribute(:theme) { |u| u.dashboard_prefs.to_h["theme"] } # ondaB2 (B11)
  # issues#126: modo cliente (casca enxuta). O app só obedece: esconde abas e menu, sem decidir por papel.
  attribute(:client_mode, &:client_mode?)
  # Menu lateral do app (issues minha-automacao-app#23): a ordem e os escondidos que a pessoa escolheu na web
  # (Aparência), as mesmas chaves do `sidebar_entries` (`home`, `dash:<id>`…). Só lê; listas vazias sem escolha.
  attribute(:sidebar) do |u|
    prefs = u.dashboard_prefs.to_h["sidebar"].to_h
    { order: Array(prefs["order"]).map(&:to_s), hidden: Array(prefs["hidden"]).map(&:to_s) }
  end
  attributes :created_at
end
