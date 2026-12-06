# Pacote instalado (Pacote 3, a loja de pacotes declarativos). `manifest` é
# o da versão em uso; `installed` lista o que ele pôs nos registros do local
# ([{type, key, id}]), para atualizar e remover sem tocar no que é do usuário.
# `field_values`: o de-para do kit (papel → ponto, lista de pontos ou área),
# reaproveitado na atualização (Packages::Kit).
class Package < ApplicationRecord
  include Auditable

  acts_as_tenant :tenant

  belongs_to :site

  validates :key, :name, :version, :source_url, presence: true
  validates :key, uniqueness: { scope: :site_id }

  audited_attributes :key, :version

  scope :ordered, -> { order(:name) }

  def items = Array(manifest["items"])
  def kit? = Packages::Kit.kit?(manifest)
  # Avisos da última instalação (automação editada que ficou com a versão nova no rascunho).
  def warnings = @warnings ||= []
  # Refs que a pessoa editou, apurados antes de instalar: o blueprint do kit,
  # ao mudar, já refaz o rascunho das automações ligadas (Blueprint#propagate!).
  attr_writer :edited_refs
  def edited?(type, key) = Array(@edited_refs).any? { |r| r["type"] == type && r["key"] == key }
  def ref(type, key) = Array(installed).find { |r| r["type"] == type && r["key"] == key }
end
