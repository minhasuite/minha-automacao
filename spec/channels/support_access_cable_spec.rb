require "rails_helper"

# issues#133: acesso técnico no /cable. Com a liberação vencida o PointsChannel recusa a assinatura e a conferência
# periódica para o stream; o ApiChannel solta a escuta do local.
RSpec.describe "Acesso técnico no /cable", type: :channel do
  let(:owner) { create(:user) }
  let(:tenant) { owner.tenant }
  let(:point) { within(tenant) { create(:point) } }
  let(:tecnico) { create(:user, tenant: tenant, role: "member") }
  let!(:access) { within(tenant) { SupportAccesses.grant!(by: owner, user: tecnico, site_ids: [ point.site_id ], hours: 1) } }

  def signed(record) = Turbo::StreamsChannel.signed_stream_name(record)

  describe PointsChannel, type: :channel do
    it "assina dentro do prazo e recusa com a liberação vencida" do
      stub_connection current_user: tecnico
      subscribe(signed_stream_name: signed(point))
      expect(subscription).to be_confirmed

      travel_to(access.expires_at + 1.second) do
        subscribe(signed_stream_name: signed(point))
        expect(subscription).to be_rejected
      end
    end

    it "a assinatura aberta para o stream quando a liberação vence" do
      stub_connection current_user: tecnico
      subscribe(signed_stream_name: signed(point))
      expect(subscription).to have_stream_from(point.to_gid_param)
      travel_to(access.expires_at + 1.second) { subscription.recheck_access! }
      expect(subscription.streams).to be_empty
    end
  end

  describe ApiChannel, type: :channel do
    it "solta a escuta do local com a liberação encerrada" do
      stub_connection current_user: tecnico
      subscribe
      subscription.subscribe_events(1, point.site, "*")
      expect(subscription.streams).not_to be_empty
      within(tenant) { SupportAccesses.revoke!(access, by: owner) }
      subscription.recheck_access!
      expect(subscription.streams).to be_empty
    end
  end
end
