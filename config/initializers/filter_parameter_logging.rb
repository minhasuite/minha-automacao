Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :id_token, :code, :code_verifier, :credential, :tunnel_token,
  # Rotas da Minha Eva (minhasuite/issues#330): o pedido (nome do ponto, área, valor), a versão e o motivo nunca vão ao log.
  :argumentos, :versao, :motivo
]
