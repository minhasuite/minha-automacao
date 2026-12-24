# Avisos na tela da TV (minha-automacao-app#30): a TV (DeviceToken `tv`, token =
# id de instalação do app) assina `{channel: "TvChannel", token: "<id>"}` pela
# mesma conexão do app (`?access_token=`) e recebe o que o Push::Tv transmite ao
# stream só daquele aparelho (`DeviceToken#tv_stream`): o aviso e o `clear`.
# Aparelho de outra pessoa (ou que não é TV) é recusado. A cada RECHECK, como no
# ApiChannel, pessoa desativada ou aparelho removido/reatribuído para o stream;
# `User#disable!` já derruba a conexão inteira.
class TvChannel < ActionCable::Channel::Base
  RECHECK = 1.minute

  periodically :recheck_access!, every: RECHECK

  def subscribed
    device = allowed_device
    return reject unless device

    @device_id = device.id
    stream_from device.tv_stream, coder: ActiveSupport::JSON
  end

  def recheck_access!
    return if @device_id.nil? || allowed_device&.id == @device_id

    @device_id = nil
    stop_all_streams
  end

  private

  def allowed_device
    user = User.find_by(id: current_user.id)
    return if user.nil? || user.disabled?

    user.device_tokens.tv.find_by(token: params[:token].to_s.presence)
  end
end
