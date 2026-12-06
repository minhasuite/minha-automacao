require "rails_helper"

# issues#133: acesso técnico temporário. Registro à parte do papel normal, papel efetivo = o maior dos dois,
# prazo conferido a cada pedido, AuditEvent de liberar/encerrar/vencer e avisos uma vez só.
RSpec.describe SupportAccesses do
  let(:owner) { create(:user, name: "Teste Dono") }
  let(:tenant) { owner.tenant }
  let!(:casa) { within(tenant) { create(:site, name: "Casa") } }
  let!(:loja) { within(tenant) { create(:site, name: "Loja") } }
  let(:tecnico) { create(:user, tenant: tenant, role: "member", name: "Teste Técnico") }

  def grant(**opts) = within(tenant) { described_class.grant!(by: owner, user: tecnico, site_ids: [ casa.id ], hours: 4, **opts) }
  def role(site, user = tecnico) = within(tenant) { site.reload.role_for(user) }
  def audits(action) = AuditEvent.where(tenant_id: tenant.id, action: action)

  describe ".grant!" do
    it "libera só nos locais escolhidos, sem mexer no papel normal, e volta o papel antigo no fim" do
      within(tenant) { SiteMembership.create!(site: casa, user: tecnico, role: "guest") }
      access = grant(site_ids: [ casa.id ])
      expect(access.expires_at).to be_within(5.seconds).of(4.hours.from_now)
      expect([ role(casa), role(loja) ]).to eq([ "technician", nil ])
      expect(within(tenant) { SiteMembership.find_by(user: tecnico).role }).to eq("guest")
      expect(within(tenant) { Site.visible_to(tecnico).pluck(:name) }).to contain_exactly("Casa")
      expect(tecnico.reload.client_mode?).to be(false)

      travel_to(4.hours.from_now + 1.second) do
        expect(role(casa)).to eq("guest")
        expect(tecnico.reload.client_mode?).to be(true)
      end
    end

    it "papel normal maior que técnico continua valendo (o maior dos dois)" do
      within(tenant) { SiteMembership.create!(site: casa, user: tecnico, role: "owner") }
      grant
      expect(role(casa)).to eq("owner")
    end

    it "mudar o papel normal durante o período não mexe na liberação" do
      m = within(tenant) { SiteMembership.create!(site: casa, user: tecnico, role: "guest") }
      access = grant
      within(tenant) { m.update!(role: "operator") }
      expect(role(casa)).to eq("technician")
      expect(access.reload).to be_active
      expect(audits("update").where(auditable_type: "SiteMembership")).to exist
    end

    it "conta para o Mapa, os painéis e a coluna de locais" do
      within(tenant) { SiteMembership.create!(site: casa, user: tecnico, role: "guest", dashboard_ids: []) }
      expect(within(tenant) { Maps.allowed?(tecnico) }).to be(false)
      expect(tecnico.dashboard_ids_for(casa.id)).to eq([])
      grant
      expect(within(tenant) { Maps.allowed?(tecnico) }).to be(true)
      expect(tecnico.reload.dashboard_ids_for(casa.id)).to be_nil
    end

    it "aceita data própria futura em até 30 dias" do
      access = grant(hours: nil, until_at: 10.days.from_now)
      expect(access.expires_at).to be_within(1.second).of(10.days.from_now)
    end

    it "recusa: quem não é dono, admin, dono, desativado, data passada ou além de 30 dias, sem local, duração estranha e duas ativas" do
      admin = create(:user, tenant: tenant, role: "admin")
      expect { within(tenant) { described_class.grant!(by: admin, user: tecnico, site_ids: [ casa.id ], hours: 1) } }
        .to raise_error(SupportAccesses::Error, /Só o dono/)
      expect { within(tenant) { described_class.grant!(by: owner, user: admin, site_ids: [ casa.id ], hours: 1) } }.to raise_error(SupportAccesses::Error)
      expect { within(tenant) { described_class.grant!(by: owner, user: owner, site_ids: [ casa.id ], hours: 1) } }.to raise_error(SupportAccesses::Error)
      expect { grant(hours: nil, until_at: 1.minute.ago) }.to raise_error(SupportAccesses::Error, /futuro/)
      expect { grant(hours: nil, until_at: 31.days.from_now) }.to raise_error(SupportAccesses::Error, /30 dias/)
      expect { grant(site_ids: []) }.to raise_error(SupportAccesses::Error, /local/)
      expect { grant(hours: 5) }.to raise_error(SupportAccesses::Error, /duração/)
      expect { grant(hours: "4abc") }.to raise_error(SupportAccesses::Error, /duração/)
      grant
      expect { grant }.to raise_error(SupportAccesses::Error, /Já há/)
      within(tenant) { SupportAccess.update_all(revoked_at: Time.current) } # rubocop:disable Rails/SkipsModelValidations
      tecnico.disable!
      expect { grant }.to raise_error(SupportAccesses::Error, /desativada/)
      expect(within(tenant) { SupportAccess.count }).to eq(1)
    end

    it "grava o AuditEvent support.grant com os locais e o prazo" do
      access = grant(site_ids: [ casa.id, loja.id ])
      ev = audits("support.grant").sole
      expect(ev.user_id).to eq(owner.id)
      expect(ev.auditable_id).to eq(access.id)
      expect(ev.details).to include("sites" => %w[Casa Loja], "expires_at" => access.expires_at.iso8601, "person" => "Teste Técnico")
    end
  end

  describe ".revoke!" do
    it "encerra na hora, audita quem encerrou, derruba o /cable e avisa o técnico" do
      access = grant
      conns = ActionCable.server.remote_connections.where(current_user: tecnico)
      allow(ActionCable.server.remote_connections).to receive(:where).with(current_user: tecnico).and_return(conns)
      allow(conns).to receive(:disconnect)

      within(tenant) { described_class.revoke!(access, by: owner) }
      expect(access.reload).to have_attributes(revoked_by_id: owner.id, status: "revoked")
      expect(role(casa)).to be_nil
      expect(conns).to have_received(:disconnect)
      expect(audits("support.revoke").sole).to have_attributes(user_id: owner.id)
      expect(within(tenant) { Notification.where(user: tecnico).pluck(:dedup_key) }).to eq([ "support:#{access.id}:end:user" ])

      within(tenant) { described_class.sweep!(5.hours.from_now) }
      expect(audits("support.expire")).to be_empty
    end
  end

  describe ".sweep!" do
    let!(:access) { grant }

    it "aviso de 15 min para quem liberou, uma vez" do
      2.times { described_class.sweep!(access.expires_at - 10.minutes) }
      notes = within(tenant) { Notification.where(dedup_key: "support:#{access.id}:warn").to_a }
      expect(notes.map(&:user_id)).to eq([ owner.id ])
      expect(access.reload.warned_at).to be_present
      expect(audits("support.expire")).to be_empty
    end

    it "não avisa os 15 min de liberação já encerrada" do
      within(tenant) { described_class.revoke!(access, by: owner) }
      described_class.sweep!(access.expires_at - 10.minutes)
      expect(within(tenant) { Notification.where(dedup_key: "support:#{access.id}:warn") }).to be_empty
    end

    it "no vencimento: support.expire sem usuário, /cable derrubado e aviso para os dois, uma vez só em duas rodadas" do
      conns = ActionCable.server.remote_connections.where(current_user: tecnico)
      allow(ActionCable.server.remote_connections).to receive(:where).with(current_user: tecnico).and_return(conns)
      allow(conns).to receive(:disconnect)

      travel_to(access.expires_at + 30.seconds) do
        2.times { described_class.sweep! }
        expect(audits("support.expire").count).to eq(1)
        expect(audits("support.expire").sole.user_id).to be_nil
        expect(conns).to have_received(:disconnect).once
        keys = within(tenant) { Notification.order(:created_at).pluck(:user_id, :dedup_key) }
        expect(keys).to include([ owner.id, "support:#{access.id}:end" ], [ tecnico.id, "support:#{access.id}:end:user" ])
        expect(within(tenant) { Notification.where("dedup_key LIKE ?", "support:%:end%").count }).to eq(2)
      end
    end

    it "o job chama a varredura" do
      allow(described_class).to receive(:sweep!)
      SupportAccessSweepJob.perform_now
      expect(described_class).to have_received(:sweep!)
    end
  end

  it "entra no zerar e no exportar da instalação" do
    grant
    expect(Accounts::WipeData::MODELS).to include(SupportAccess)
    expect(Accounts::ExportData.call(tenant, owner)[:support_accesses].size).to eq(1)
  end
end
