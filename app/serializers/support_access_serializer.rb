# Acesso técnico temporário (issues#133): pessoa, locais, prazo, tempo restante e quem liberou/encerrou.
class SupportAccessSerializer < ApplicationSerializer
  attributes :id, :site_ids, :expires_at, :revoked_at, :created_at
  attribute(:status) { |a| a.status }
  attribute(:remaining_s) { |a| a.remaining_s }
  attribute(:user) { |a| { id: a.user_id, name: a.user.name, email: a.user.email } }
  attribute(:sites) { |a| a.sites.map { |s| { id: s.id, name: s.name } } }
  attribute(:granted_by) { |a| a.granted_by && { id: a.granted_by_id, name: a.granted_by.name } }
  attribute(:revoked_by) { |a| a.revoked_by && { id: a.revoked_by_id, name: a.revoked_by.name } }
end
