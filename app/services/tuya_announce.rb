# Anúncio UDP dos aparelhos Tuya na rede (o que o LocalTuya/tinytuya usa para
# achar o IP): a cada poucos segundos o aparelho manda em broadcast o
# device_id (`gwId`), o IP e a versão do protocolo.
#
#   6666  3.1, quadro 55AA com o JSON em claro
#   6667  3.3/3.4, quadro 55AA com o JSON em AES-128-ECB (chave UDP pública)
#   6699  3.5, quadro 6699 com AES-128-GCM (mesma chave; o cabeçalho é o AAD)
#
# Ruby puro (sem Rails): o bin/tuya-udp-watch usa o mesmo arquivo (issues#115).
# Pacote que não decodifica = nil, nunca exceção.
require "json"
require "openssl"
require "zlib"

module TuyaAnnounce
  # Chave UDP pública da Tuya (md5 de "yGAdlopoPVldABfn"), a mesma do tinytuya.
  KEY = OpenSSL::Digest::MD5.digest("yGAdlopoPVldABfn")
  PREFIX_55AA = 0x000055AA
  SUFFIX_55AA = 0x0000AA55
  PREFIX_6699 = 0x00006699
  SUFFIX_6699 = 0x00009966
  IPV4 = /\A(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\z/

  module_function

  # → {"device_id", "ip", "version"} ou nil.
  def parse(data)
    data = data.to_s.b
    return nil if data.bytesize < 24

    json = case data.unpack1("N")
    when PREFIX_55AA then payload_55aa(data)
    when PREFIX_6699 then payload_6699(data)
    end
    announce(json)
  rescue OpenSSL::Cipher::CipherError, ArgumentError, JSON::ParserError, EncodingError, TypeError
    nil
  end

  # Quadro 55AA: prefixo, seq, cmd, tamanho | [retcode] corpo | crc, sufixo.
  # Corpo que não começa com "{" está cifrado (6667).
  def payload_55aa(data)
    len = data.byteslice(12, 4).unpack1("N")
    return nil unless len >= 8 && data.bytesize >= 16 + len

    frame = data.byteslice(0, 16 + len)
    return nil unless frame.byteslice(-4, 4).unpack1("N") == SUFFIX_55AA
    return nil unless frame.byteslice(-8, 4).unpack1("N") == Zlib.crc32(frame.byteslice(0, 16 + len - 8))

    body = strip_retcode(frame.byteslice(16, len - 8))
    body.start_with?("{") ? body : ecb(body)
  end

  # Quadro 6699 (3.5): prefixo, 2 bytes, seq, cmd, tamanho | iv(12) cifra tag(16) | sufixo.
  def payload_6699(data)
    len = data.byteslice(14, 4).unpack1("N")
    return nil unless len > 28 && data.bytesize >= 18 + len + 4
    return nil unless data.byteslice(18 + len, 4).unpack1("N") == SUFFIX_6699

    body = data.byteslice(18, len)
    c = OpenSSL::Cipher.new("aes-128-gcm").decrypt
    c.key = KEY
    c.iv = body.byteslice(0, 12)
    c.auth_tag = body.byteslice(-16, 16)
    c.auth_data = data.byteslice(4, 14)
    strip_retcode(c.update(body.byteslice(12, len - 28)) + c.final)
  end

  def ecb(body)
    c = OpenSSL::Cipher.new("aes-128-ecb").decrypt
    c.key = KEY
    c.update(body) + c.final
  end

  # Retcode de 4 bytes antes do JSON (0x000000xx), quando vem.
  def strip_retcode(body)
    body.bytesize >= 4 && (body.unpack1("N") & 0xFFFFFF00).zero? && !body.start_with?("{") ? body.byteslice(4..) : body
  end

  def announce(json)
    return nil unless json

    h = JSON.parse(json.dup.force_encoding("UTF-8"))
    return nil unless h.is_a?(Hash)

    id = (h["gwId"] || h["devId"]).to_s.strip
    ip = h["ip"].to_s.strip
    return nil if id.empty? || id.size > 64 || !IPV4.match?(ip)

    version = h["version"].to_s.strip[0, 8]
    { "device_id" => id, "ip" => ip, "version" => (version unless version.empty?) }.compact
  end

  # Quadro de anúncio como o aparelho manda (testes e o simulador): 3.1 em
  # claro, 3.3/3.4 cifrado, 3.5 no quadro 6699.
  def build(payload, version: "3.3", seq: 1)
    json = payload.is_a?(String) ? payload : JSON.generate(payload)
    return build_6699(json, seq) if version.to_s == "3.5"

    body = version.to_s == "3.1" ? json.b : ecb_encrypt(json)
    body = [ 0 ].pack("N") + body
    head = [ PREFIX_55AA, seq, 0x13, body.bytesize + 8 ].pack("N4")
    frame = head + body
    frame + [ Zlib.crc32(frame), SUFFIX_55AA ].pack("N2")
  end

  def ecb_encrypt(json)
    c = OpenSSL::Cipher.new("aes-128-ecb").encrypt
    c.key = KEY
    c.update(json) + c.final
  end

  def build_6699(json, seq)
    iv = OpenSSL::Random.random_bytes(12)
    plain = [ 0 ].pack("N") + json.b
    len = 12 + plain.bytesize + 16
    head = [ PREFIX_6699 ].pack("N") + [ 0 ].pack("n") + [ seq, 0x13, len ].pack("N3")
    c = OpenSSL::Cipher.new("aes-128-gcm").encrypt
    c.key = KEY
    c.iv = iv
    c.auth_data = head.byteslice(4, 14)
    cipher = c.update(plain) + c.final
    head + iv + cipher + c.auth_tag + [ SUFFIX_6699 ].pack("N")
  end
end
