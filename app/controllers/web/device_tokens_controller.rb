module Web
  # Aparelhos do app em Meus aparelhos (minha-automacao-app#30): "Mostrar na TV"
  # liga e desliga o aviso na tela de cada TV (DeviceToken `tv`) e remover tira o
  # aparelho (celular ou TV) da pessoa. O app do celular vê a mesma tela pelo AppScreen.
  class DeviceTokensController < ApplicationController
    def update
      device = current_user.device_tokens.tv.find(params[:id])
      device.update!(show_on_tv: ActiveModel::Type::Boolean.new.cast(params[:show_on_tv]))
      redirect_to push_subscriptions_path, notice: t(device.show_on_tv ? "notices.tv_on" : "notices.tv_off")
    end

    def destroy
      current_user.device_tokens.find(params[:id]).destroy!
      redirect_to push_subscriptions_path, notice: t("notices.push_removed")
    end
  end
end
