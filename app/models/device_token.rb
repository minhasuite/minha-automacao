# Aparelho do app nativo que recebe push. Não é tenant-scoped: o push roda em
# background e chega pelo usuário.
#
# - `android`/`ios`: token FCM (Push::Fcm).
# - `tv` (minha-automacao-app#30): a TV (Fire TV, Android TV) com o app aberto ou
#   em segundo plano. O token é o id de instalação gerado pelo app; o aviso chega
#   pelo /cable (TvChannel, stream só deste aparelho) via Push::Tv, nunca pelo FCM.
#   `show_on_tv` é o "Mostrar na TV" de Meus aparelhos.
class DeviceToken < ApplicationRecord
  belongs_to :user

  MOBILE = %w[android ios].freeze
  PLATFORMS = (MOBILE + %w[tv]).freeze

  scope :mobile, -> { where(platform: MOBILE) }
  scope :tv, -> { where(platform: "tv") }
  scope :showing_on_tv, -> { tv.where(show_on_tv: true) }

  validates :token, presence: true, uniqueness: true
  validates :platform, inclusion: { in: PLATFORMS }

  def tv? = platform == "tv"

  # Stream do Action Cable só deste aparelho (TvChannel).
  def tv_stream = "tv:#{id}"
end
