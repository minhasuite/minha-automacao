module Api
  module V1
    # Serviço tuya-udp-watch (issues#115), com chave de integração "write":
    #   POST /tuya/announces {announces: [{device_id, ip, version}]}
    # Casa com aparelho `tuya_local` ou `tuya_cloud` já cadastrado (external_id =
    # device_id) nos locais da chave e grava o IP visto e quando
    # (`announced_host`/`announced_at`), sem trocar o `address.host`: quem troca é a
    # rotina diária de aparelhos sem sinal (SignalReport) e o "Usar o IP novo" da
    # Saúde dos aparelhos. O `tuya_cloud` com local_key vai para a fila da rede
    # local (Tuya::GoLocal, no máximo uma vez por hora por aparelho; a versão
    # anunciada é a primeira a testar). device_id desconhecido é ignorado (não
    # cadastra aparelho).
    class TuyaAnnouncesController < BaseController
      self.key_actions = { create: "write" }
      MAX = 200

      def create
        list = params.permit(announces: %i[device_id ip version]).to_h.fetch("announces", []).first(MAX)
        valid = list.select { |a| a["device_id"].present? && TuyaAnnounce::IPV4.match?(a["ip"].to_s) }
        by_id = valid.to_h { |a| [ a["device_id"].to_s, a["ip"].to_s ] }
        versions = valid.to_h { |a| [ a["device_id"].to_s, a["version"].to_s ] }
        devices = Device.where(driver: Tuya::GoLocal::DRIVERS, external_id: by_id.keys, site_id: manageable_site_ids, removed_at: nil).to_a
        now = Time.current
        devices.each do |d|
          d.update_columns(announced_host: by_id[d.external_id], announced_at: now) # rubocop:disable Rails/SkipsModelValidations
          Tuya::GoLocal.queue_announce(d, version: versions[d.external_id]) if d.driver == "tuya_cloud"
        end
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
