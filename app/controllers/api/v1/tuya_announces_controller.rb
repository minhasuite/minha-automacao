module Api
  module V1
    # Serviço tuya-udp-watch (issues#115), com chave de integração "write":
    #   POST /tuya/announces {announces: [{device_id, ip, version}]}
    # Casa só com aparelho `tuya_local` já cadastrado (external_id = device_id)
    # nos locais da chave e grava o IP visto e quando (`announced_host`/`announced_at`),
    # sem trocar o `address.host`: quem troca é a rotina diária de aparelhos sem
    # sinal (SignalReport) e o "Usar o IP novo" da Saúde dos aparelhos.
    # device_id desconhecido é ignorado (não cadastra aparelho).
    class TuyaAnnouncesController < BaseController
      self.key_actions = { create: "write" }
      MAX = 200

      def create
        list = params.permit(announces: %i[device_id ip version]).to_h.fetch("announces", []).first(MAX)
        by_id = list.filter_map { |a| [ a["device_id"].to_s, a["ip"].to_s ] if a["device_id"].present? && TuyaAnnounce::IPV4.match?(a["ip"].to_s) }.to_h
        devices = Device.where(driver: "tuya_local", external_id: by_id.keys, site_id: manageable_site_ids, removed_at: nil)
        now = Time.current
        devices.each { |d| d.update_columns(announced_host: by_id[d.external_id], announced_at: now) } # rubocop:disable Rails/SkipsModelValidations
        render_data({ "matched" => devices.size, "ignored" => by_id.size - devices.map(&:external_id).uniq.size })
      end

      private

      # Com chave: os locais dela; pelo app: os que a pessoa cadastra (técnico+).
      def manageable_site_ids
        visible_sites.select { |s| SiteMembership.allowed?(s.role_for(current_user), :manage) }.map(&:id)
      end
    end
  end
end
