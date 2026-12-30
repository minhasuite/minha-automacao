module Drivers
  # Tuya local (LAN). Ponto ↔ dps por `points.address` ({"dps" => "1"}); em
  # número, valor = bruto × scale + offset (consumo em décimos de W etc.).
  # Com o ouvinte ligado no aparelho (`listen`), o comando sai pela conexão
  # dele e o empurrão de status atualiza o ponto; senão abre uma conexão só
  # para o comando.
  class TuyaLocal
    def self.connection_for(device)
      raise Error, "Dispositivo sem host, device_id ou local_key." if device.address["host"].blank? || device.external_id.blank? || device.credential.blank?

      Tuya::Connection.new(host: device.address["host"], device_id: device.external_id, local_key: device.credential,
                           version: device.address["version"].presence || "3.3", port: (device.address["port"] || Tuya::Connection::PORT).to_i)
    end

    class Error < StandardError; end

    # Cofre de segredos (issues#146): troca guiada da local_key. Teste só de leitura com a chave nova, sem gravar:
    # uma conexão curta de estado, uma tentativa, nenhum comando.
    def self.secret_required?(_device) = true
    def self.secret_hint = I18n.t("secrets.hints.tuya_local")

    def self.secret_test(device, value)
      raise Error, I18n.t("secrets.errors.no_address") if device.address["host"].blank? || device.external_id.blank?

      conn = Tuya::Connection.new(host: device.address["host"], device_id: device.external_id, local_key: value,
                                  version: device.address["version"].presence || "3.3", port: (device.address["port"] || Tuya::Connection::PORT).to_i).connect
      conn.status
    ensure
      conn&.close
    end

    # Grava nos pontos do aparelho os dps recebidos. `push`: veio do aparelho
    # sozinho (ouvinte); ponto `push_only` (mensagem de evento, como o
    # movimento da câmera) ignora o estado completo, que repete a última;
    # ponto `accumulate` (energia `add_ele`) soma o acréscimo ao total.
    # `cloud`: veio da nuvem (TuyaCloud.report), que só grava o contato dela.
    #
    # Aparelho com IP sem sinal na rede local: o valor da nuvem entra, mas o
    # ponto indisponível continua indisponível (quem devolve o "bom" é a
    # resposta local). Antes, a conferência da nuvem (CloudListener, a cada
    # 10 min) punha o ponto em "bom" e a leitura local o derrubava de novo, e
    # cada volta era um evento de qualidade e uma mudança na contagem de pontos
    # indisponíveis (o aviso repetido de aparelho sem sinal, issues#115).
    def self.report(device, dps, at: Time.current, push: false, cloud: false)
      cloud ? TuyaCloud.seen!(device, at: at) : device.update_columns(status: "online", last_seen_at: at)
      held = cloud && device.local_address? && Reliability::NO_SIGNAL.include?(device.status)
      device.points.each do |point|
        if point.capability == "remote" # o valor do controle remoto é dos botões aprendidos (Remotes), não do dp
          point.report!(point.value, at: at) unless cloud || point.quality == "good" # a resposta local devolve a qualidade
          next
        end

        dp = point.address["dps"]&.to_s
        next unless dp && dps.key?(dp) && (push || !point.address["push_only"])
        # Correção manual ("Redefinir estado") vale até o aparelho empurrar um evento.
        next if !push && Points::Reset.held?(point)

        Points::Reset.release!(point) if push
        value = point.from_raw(dps[dp])
        value = point.value.to_f + value if point.address["accumulate"] && value.is_a?(Numeric) # acréscimo → total
        next if value.nil? && point.address["decode"] # decodificado nil = mensagem de outro tipo

        point.report!(value, at: at, quality: held && point.quality == "unavailable" ? "unavailable" : "good")
      end
    end

    # Leitura periódica (Polling): conexão curta, estado completo, fecha.
    def self.poll(device)
      conn = connection_for(device).connect
      report(device, conn.status)
    ensure
      conn&.close
    end

    # "Reconectar": tenta a versão gravada e depois as outras (só leitura de
    # estado); a que responder fica no endereço do aparelho.
    VERSIONS = %w[3.3 3.4 3.5 3.1].freeze
    def self.reconnect(device)
      error = nil
      ([ device.address["version"] ] + VERSIONS).compact.uniq.each do |v|
        device.address = device.address.merge("version" => v)
        poll(device)
        device.update_columns(address: device.address)
        return v
      rescue StandardError => e
        error = e
      end
      device.restore_attributes([ :address ])
      raise error
    end

    def self.unavailable!(device)
      return if IrClimate.local?(device) # ar IR com conjunto (issues#414): a qualidade segue o hub local, não a nuvem

      device.update_columns(status: "offline")
      device.points.each { |p| p.report!(p.value, quality: "unavailable") unless p.quality == "unavailable" }
    end

    def execute(point, command, value)
      return Remotes.execute(self, point, command, value.to_s.squish) if point.capability == "remote" # Pacote 1: hub IR
      dp = point.address["dps"].presence&.to_s or raise Error, "Ponto sem dps no endereço."
      device = point.device
      # A nuvem fica de reserva (issues#416): sem IP na rede, ou com a conexão local que nem abriu (nada saiu,
      # Transient::NotSent), vai pela conta. Depois que algo saiu pela rede, o erro sobe (nunca repete o comando).
      cloud = point.address["code"].present? && device.integration.present?
      return TuyaCloud.new.execute(point, command, value) if device.address["host"].blank? && cloud

      new_value = Points::Command.new(point, command, value).new_value
      dps = point.raw_writes(new_value, "tuya_local")&.to_h { |a, raw| [ a["dps"].to_s, raw ] } || { dp => point.to_raw(new_value) }

      if (live = Tuya::Listener.connection(device.id))
        begin
          live.write_dps(dps) # o empurrão de status chega no ouvinte e atualiza o ponto
        rescue StandardError => e
          raise unless cloud && e.is_a?(Transient::NotSent)

          TuyaCloud.new.execute(point, command, value)
        end
      else
        begin
          conn = self.class.connection_for(device).connect
        rescue StandardError => e
          raise unless cloud && e.is_a?(Transient::NotSent)

          return TuyaCloud.new.execute(point, command, value)
        end
        begin
          conn.set(dps)
          self.class.report(device, conn.status) # estado completo: medição junto
        ensure
          conn.close
        end
      end
    end

    # Pacote 1: controle remoto pelo hub IR da Tuya (Smart IR, dp 201 manda e
    # aprende, dp 202 traz o código aprendido; endereços vêm do `remotes` do
    # tuya.yml). Transporte do Remotes: `send_code` e `learn`.
    LEARN_S = 20
    IR_FORMAT = "tuya" # código que o send_code aceita (IrCodes::Convert): pulsos em µs, 16 bits LE, em Base64

    def send_code(point, code)
      a = point.address
      ir_write(point.device, a["dps"] => JSON.generate({ control: "send_ir", head: "", key1: "#{a['key_prefix']}#{code}", type: 0, delay: 300 }))
    end

    # ponytail: conexão curta própria; com o ouvinte (`listen`) ligado no hub o
    # aparelho de conexão única pode recusar: desligue o ouvinte para aprender.
    def learn(point)
      a = point.address
      conn = self.class.connection_for(point.device).connect
      begin
        conn.write_dps(a["dps"] => JSON.generate({ control: "study" }))
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + LEARN_S
        while (left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)) > 0
          code = conn.read(left)&.dps.to_h[a["learn_dps"].to_s]
          return code if code.present?
        end
        nil
      ensure
        conn.write_dps(a["dps"] => JSON.generate({ control: "study_exit" })) rescue nil # rubocop:disable Style/RescueModifier -- sair do aprendizado é melhor esforço
        conn.close
      end
    end

    private

    def ir_write(device, dps)
      if (live = Tuya::Listener.connection(device.id))
        live.write_dps(dps)
      else
        conn = self.class.connection_for(device).connect
        begin
          conn.write_dps(dps)
        ensure
          conn.close
        end
      end
    end
  end
end
