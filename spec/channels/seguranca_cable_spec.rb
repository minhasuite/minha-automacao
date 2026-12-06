require "rails_helper"

# Revisão de segurança, parte 2 (docs/seguranca.md), item 2.5 (e o /cable de 2.2, 2.3 e 2.6): conexão só
# com sessão ou access token válidos; assinatura só de local com papel, inclusive depois de assinar.
RSpec.describe "Segurança: /cable", type: :channel do
  let!(:amb) { Seguranca::Ambiente.criar!(out: StringIO.new) }
  let(:tenant) { dono.tenant }
  let(:dono) { amb[:pessoas][:dono] }
  let(:membro) { amb[:pessoas][:membro] } # resident na Casa
  let(:convidado) { amb[:pessoas][:convidado] } # guest na Casa
  let(:casa) { amb[:locais].fetch("Casa Seg") }
  let(:luz) { amb[:pontos][0] }
  let(:portao) { amb[:pontos][2] }

  def access(user) = ApiToken.issue(user)[1]
  def session_of(user) = { user_id: user.id, pwd: user.password_digest.to_s.last(10) }
  def signed(record) = Turbo::StreamsChannel.signed_stream_name(record)

  describe ApplicationCable::Connection, type: :channel do
    it "C1 conecta com sessão web ou access token válidos" do
      connect "/cable", session: session_of(membro)
      expect(connection.current_user).to eq(membro)
      connect "/cable", params: { access_token: access(membro) }
      expect(connection.current_user).to eq(membro)
    end

    it "C2 recusa sem credencial, token vencido, revogado, de outro cliente (Alexa) e chave de serviço" do
      expect { connect "/cable" }.to have_rejected_connection

      vencido = access(membro)
      travel_to(31.minutes.from_now) { expect { connect "/cable", params: { access_token: vencido } }.to have_rejected_connection }

      token, plain, = ApiToken.issue(membro)
      token.revoke!
      expect { connect "/cable", params: { access_token: plain } }.to have_rejected_connection

      expect { connect "/cable", params: { access_token: amb[:alexa] } }.to have_rejected_connection
      expect { connect "/cable", params: { access_token: amb[:chaves]["read"] } }.to have_rejected_connection
      expect { connect "/cable", headers: { "X-Api-Key" => amb[:chaves]["read"] } }.to have_rejected_connection
    end

    it "C3 achado corrigido: pessoa desativada não conecta nem pela sessão web nem pelo token" do
      sessao = session_of(membro)
      token = access(membro)
      membro.disable!
      expect { connect "/cable", session: sessao }.to have_rejected_connection
      expect { connect "/cable", params: { access_token: token } }.to have_rejected_connection
    end

    it "C4 desativar derruba as conexões abertas da pessoa" do
      server = ActionCable.server.remote_connections.where(current_user: membro)
      allow(ActionCable.server.remote_connections).to receive(:where).and_return(server)
      allow(server).to receive(:disconnect)
      membro.disable!
      expect(server).to have_received(:disconnect).with(reconnect: false)
    end
  end

  describe PointsChannel, type: :channel do
    it "C5 recusa local de outra instalação, sem papel e com papel vencido" do
      fora = create(:user, email: "fora@teste.com")
      stub_connection current_user: fora
      subscribe(signed_stream_name: signed([ casa, :points ]))
      expect(subscription).to be_rejected

      sem = create(:user, tenant: tenant, role: "member", email: "sem@teste.com")
      stub_connection current_user: sem
      subscribe(signed_stream_name: signed(luz))
      expect(subscription).to be_rejected

      within(tenant) { SiteMembership.find_by!(site: casa, user: membro).update!(expires_at: 1.hour.from_now) }
      travel_to(2.hours.from_now) do
        stub_connection current_user: membro
        subscribe(signed_stream_name: signed([ casa, :points ]))
        expect(subscription).to be_rejected
      end
    end

    it "C6 achado corrigido: assinatura aberta para quando o papel vence, sai ou a pessoa é desativada" do
      within(tenant) { SiteMembership.find_by!(site: casa, user: membro).update!(expires_at: 1.hour.from_now) }
      stub_connection current_user: membro
      subscribe(signed_stream_name: signed([ casa, :points ]))
      expect(subscription).to have_stream_from("#{casa.to_gid_param}:points")

      subscription.recheck_access!
      expect(subscription.streams).not_to be_empty
      travel_to(2.hours.from_now) { subscription.recheck_access! }
      expect(subscription.streams).to be_empty

      stub_connection current_user: convidado
      subscribe(signed_stream_name: signed(luz))
      expect(subscription.streams).not_to be_empty
      convidado.update!(disabled_at: Time.current)
      subscription.recheck_access!
      expect(subscription.streams).to be_empty
    end
  end

  describe ApiChannel, type: :channel do
    let(:seq) { [ 0 ] }

    def run(type, **fields)
      perform :command, { "id" => (seq[0] += 1), "type" => type }.merge(fields.stringify_keys)
      transmissions.last
    end

    it "C7 subscribe_events e call_command recusam local de outra instalação, sem papel e papel vencido; risco vale" do
      outra = ActsAsTenant.with_tenant(create(:user, email: "fora@teste.com").tenant) { create(:site) }
      stub_connection current_user: convidado
      subscribe
      expect(run("subscribe_events", site_id: outra.id)["error"]["code"]).to eq("not_found")
      allow(Points::Command).to receive(:call).and_return(Struct.new(:id, :status, :error).new("c1", "sent", nil))
      expect(run("call_command", point_id: luz.id, command: "on")["success"]).to be(true) # guest × normal
      expect(run("call_command", point_id: portao.id, command: "on")["error"]["code"]).to eq("unauthorized") # guest × crítico

      within(tenant) { SiteMembership.find_by!(site: casa, user: convidado).update!(expires_at: 1.hour.from_now) }
      travel_to(2.hours.from_now) do
        expect(run("subscribe_events", site_id: casa.id)["error"]["code"]).to eq("not_found")
        expect(run("call_command", point_id: luz.id, command: "on")["error"]["code"]).to eq("unauthorized")
      end
    end

    it "C8 achado corrigido: escuta aberta para quando o papel vence; pessoa desativada não comanda pela conexão aberta" do
      within(tenant) { SiteMembership.find_by!(site: casa, user: membro).update!(expires_at: 1.hour.from_now) }
      stub_connection current_user: membro
      subscribe
      expect(run("subscribe_events", site_id: casa.id, event_type: "*")["success"]).to be(true)
      expect(subscription.streams.size).to eq(2)
      travel_to(2.hours.from_now) { subscription.recheck_access! }
      expect(subscription.streams).to be_empty

      allow(Points::Command).to receive(:call).and_return(Struct.new(:id, :status, :error).new("c1", "sent", nil))
      stub_connection current_user: dono
      subscribe
      dono.update!(disabled_at: Time.current)
      expect(run("call_command", point_id: luz.id, command: "on")["error"]["code"]).to eq("unauthorized")
      expect(run("get_config")["error"]["code"]).to eq("unauthorized")
      expect(Points::Command).not_to have_received(:call)
    end
  end
end
