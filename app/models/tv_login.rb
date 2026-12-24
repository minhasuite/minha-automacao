require "digest"

# Entrar na TV sem digitar (minha-automacao-app#35), no espírito do fluxo de aparelho do RFC 8628: a TV pede um
# pedido (`start!`), mostra o código curto e o QR, e consulta (`redeem!`) até alguém já logado confirmar pelo
# celular ou pela web (`decide!`). Sem tenant, como o ApiToken (a TV ainda não tem conta). Os dois códigos ficam só
# em digest SHA-256: o `device_code` (secreto, só a TV vê) e o `user_code` (8 caracteres, vale 10 min).
#
# Uso único: aprovar e trocar por token são UPDATE condicionais (como o ApiToken.claim_code!), então dois pedidos ao
# mesmo tempo dão um resultado só.
class TvLogin < ApplicationRecord
  belongs_to :user, optional: true

  TTL = 10.minutes
  INTERVAL = 5 # segundos entre as consultas da TV
  # Sem 0/O/1/I (não se confundem lendo da TV): 32 símbolos, 8 caracteres = 2^40 combinações.
  ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".chars.freeze
  CODE_LENGTH = 8
  STATUSES = %w[pending approved denied used].freeze
  DEVICE_NAME_MAX = 60
  # Linhas vencidas somem depois de um dia (no próprio start; duram minutos).
  KEEP = 1.day

  validates :status, inclusion: { in: STATUSES }

  scope :live, -> { where("expires_at > ?", Time.current) }

  # → [registro, device_code em claro, user_code em claro (ABCD-1234)]
  def self.start!(device_name)
    where(expires_at: ...KEEP.ago).delete_all
    device_code = ApiToken.generate_token
    user_code = Array.new(CODE_LENGTH) { ALPHABET[SecureRandom.random_number(ALPHABET.size)] }.join
    login = create!(device_code_digest: digest(device_code), user_code_digest: digest(user_code),
                    device_name: device_name.to_s.squish.first(DEVICE_NAME_MAX).presence || "TV", expires_at: TTL.from_now)
    [ login, device_code, format_code(user_code) ]
  rescue ActiveRecord::RecordNotUnique
    (attempts = (attempts || 0) + 1) < 3 ? retry : raise # código repetido (2^40: quase nunca): sorteia de novo
  end

  def self.format_code(code) = "#{code[0, 4]}-#{code[4, 4]}"

  # Com ou sem hífen, maiúsculo ou minúsculo (e espaço que a pessoa digitou).
  def self.normalize_code(code) = code.to_s.upcase.gsub(/[^A-Z0-9]/, "")

  # Pedido ainda pendente e no prazo pelo código que a pessoa digitou; nil se não existe, venceu ou já foi decidido.
  def self.find_pending(user_code)
    code = normalize_code(user_code)
    return if code.length != CODE_LENGTH

    live.find_by(status: "pending", user_code_digest: digest(code))
  end

  # Aprovar ou recusar (decision: "approve"/"deny") pelo código. Grava só quem decidiu (a pessoa logada). → registro ou nil.
  def self.decide!(user_code, user, approve:)
    login = find_pending(user_code) or return
    changed = where(id: login.id, status: "pending").live
                .update_all(status: approve ? "approved" : "denied", user_id: user.id, decided_at: Time.current, updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    changed == 1 ? login.reload : nil
  end

  # A TV consulta: → [:pending | :denied | :expired | :approved, registro]. Aprovado troca por token uma vez só (o
  # UPDATE marca `used`; o segundo leva :expired). Pessoa desativada depois da aprovação: :expired.
  def self.redeem!(device_code)
    login = device_code.present? && find_by(device_code_digest: digest(device_code))
    return [ :expired, nil ] if !login || login.status == "used" || login.expires_at <= Time.current
    return [ :pending, login ] if login.status == "pending"
    return [ :denied, login ] if login.status == "denied"
    return [ :expired, login ] if login.user.nil? || login.user.disabled?

    claimed = where(id: login.id, status: "approved", used_at: nil)
                .update_all(status: "used", used_at: Time.current, updated_at: Time.current) == 1 # rubocop:disable Rails/SkipsModelValidations
    claimed ? [ :approved, login.reload ] : [ :expired, login ]
  end

  def self.digest(plain) = Digest::SHA256.hexdigest(plain.to_s)
end
