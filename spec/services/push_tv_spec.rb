require "rails_helper"

# Avisos na tela da TV (minha-automacao-app#30): Push::Tv leva o aviso pelo /cable ao aparelho `tv`, com as mesmas
# regras de silêncio, "silenciar", "só no resumo" e prioridade do celular; lido em outro aparelho, manda o clear.
RSpec.describe Push::Tv do
  include ActionCable::TestHelper

  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:member) { create(:user, tenant: tenant, role: "member") }
  let!(:tv) { owner.device_tokens.create!(token: "inst-tv-1", platform: "tv") }
  let(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before do
    stub_const("Push::TRANSPORTS", %w[Tv])
    allow(FeatureFlag).to receive(:on?).and_call_original
    allow(FeatureFlag).to receive(:on?).with("push").and_return(true)
  end

  def notify(title, user: nil, **data)
    perform_enqueued_jobs(only: SendPushJob) do
      Notifier.deliver!(%w[in_app push], kind: "aviso", title: title, user: user, data: { "site_id" => site.id }.merge(data.stringify_keys))
    end
  end

  def zone_time(hhmm) = ActiveSupport::TimeZone["America/Sao_Paulo"].parse("2026-11-12 #{hhmm}")

  it "está no Push::TRANSPORTS, sempre configurado e sem botões" do
    expect(Push.const_get(:TRANSPORTS, false)).to include("Tv") # o stub acima só troca neste spec
    expect(described_class.configured?).to be true
    expect(described_class.capabilities).not_to include(:buttons)
  end

  it "transmite à TV da pessoa com id, tag, prioridade, tempo na tela e o token; o crítico fica até o OK" do
    n = nil
    expect { n = notify("Campainha", tag: "campainha", actions: [ { "id" => "abrir", "title" => "Abrir" } ]) }
      .to have_broadcasted_to("tv:#{tv.id}").with(a_hash_including("type" => "notification", "title" => "Campainha", "tag" => "campainha",
                                                                   "priority" => "normal", "display_s" => 8))
    msg = broadcasts("tv:#{tv.id}").map { |m| JSON.parse(m) }.last
    expect(msg["actions"]).to eq([ { "id" => "abrir", "title" => "Abrir", "confirm" => nil, "confirm_title" => nil } ])
    expect(msg["alert_id"]).to be_nil
    expect(msg["notification_id"]).to eq(n.id)
    expect(Notification.from_action_token(msg["action_token"])).to eq([ n, owner ])

    expect { notify("Vazamento", priority: "critical") }
      .to have_broadcasted_to("tv:#{tv.id}").with(a_hash_including("priority" => "critical", "display_s" => nil))
    expect { notify("Importante", priority: "high") }.to have_broadcasted_to("tv:#{tv.id}").with(a_hash_including("display_s" => 8))
  end

  it "sem TV, com a TV desligada ou só com celular, nada vai para o Solid Cable" do
    tv.update!(show_on_tv: false)
    owner.device_tokens.create!(token: "fcm-1", platform: "android")
    expect(ActionCable.server).not_to receive(:broadcast)
    notify("Portão aberto")
    notify("Seu aviso", user: member)
  end

  it "o aviso de uma pessoa só chega à TV dela; o da casa vai a dono e administradores" do
    member_tv = member.device_tokens.create!(token: "inst-tv-2", platform: "tv")
    expect { notify("Da casa") }.not_to have_broadcasted_to("tv:#{member_tv.id}")
    expect { notify("Do membro", user: member) }.to have_broadcasted_to("tv:#{member_tv.id}")
    expect { notify("Do membro 2", user: member) }.not_to have_broadcasted_to("tv:#{tv.id}")
  end

  describe "silêncio, silenciar e só no resumo valem na TV" do
    it "aviso normal no silêncio não chega; crítico fura" do
      Notifications.save_user!(owner, Notifications.user_prefs(owner).merge("quiet" => { "enabled" => true, "from" => "22:00", "to" => "07:00" }))
      travel_to(zone_time("23:30")) do
        expect { notify("Portão aberto") }.not_to have_broadcasted_to("tv:#{tv.id}")
        expect { notify("Vazamento", priority: "critical") }.to have_broadcasted_to("tv:#{tv.id}")
      end
    end

    it "origem silenciada não chega" do
      point = within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "V", driver: "virtual"), key: "p.porta", name: "Porta") }
      Notifications.mute!(owner, "point:#{point.id}", 1, label: "Porta")
      expect { notify("Porta aberta", point_id: point.id) }.not_to have_broadcasted_to("tv:#{tv.id}")
    end

    it "informativo só no resumo não chega; importante chega" do
      Notifications::Settings.update(owner, { informative: "digest", digest_enabled: "1" })
      expect do
        perform_enqueued_jobs(only: SendPushJob) { Notifier.notify!(kind: "automacao", title: "Rega ligada") }
      end.not_to have_broadcasted_to("tv:#{tv.id}")
      expect { notify("Portão aberto há 10 min", priority: "high") }.to have_broadcasted_to("tv:#{tv.id}")
    end
  end

  it "a TV nunca recebe FCM" do
    owner.device_tokens.create!(token: "fcm-1", platform: "android")
    allow(Push::FcmService).to receive_messages(configured?: true, deliver: true, deliver_data: true)
    n = Notifier.notify!(kind: "aviso", title: "Oi", push: false)
    Push::Fcm.deliver(owner, Push::Message.new(n, owner))
    Push::Fcm.clear(owner, "t")
    expect(Push::FcmService).to have_received(:deliver_data).twice
    expect(Push::FcmService).not_to have_received(:deliver_data).with("inst-tv-1", anything)
  end

  it "responder um botão (update_all) e marcar lido mandam o clear; TV desligada não recebe" do
    q = Notifier.notify!(kind: "aviso", title: "Pergunta", push: false, data: { "actions" => [ { "id" => "sim", "title" => "Sim" } ] })
    expect { q.respond!("sim", owner) }.to have_broadcasted_to("tv:#{tv.id}").with(a_hash_including("type" => "clear", "notification_id" => q.id))
    n = Notifier.notify!(kind: "aviso", title: "Outro", push: false)
    tv.update!(show_on_tv: false)
    expect { n.mark_read! }.not_to have_broadcasted_to("tv:#{tv.id}")
  end

  describe "botões de comando e alerta sem tenant atual (minha-automacao-app#40)" do
    it "o payload monta actions com confirm, o filtro por papel e o alert_id no tenant de quem recebe" do
      device = within(tenant) { create(:device, site: site, name: "Teste Virtual", driver: "virtual") }
      gate = within(tenant) { create(:point, device: device, site: site, key: "garagem.portao", name: "Portão", capability: "onoff", writable: true, value: false, risk: "critical") }
      alert = within(tenant) do
        rule = AlertRule.create!(site: site, point: gate, name: "Portão aberto", operator: "eq", value: true, severity: "critical")
        Alert.create!(site: site, alert_rule: rule, point: gate, opened_at: 5.minutes.ago)
      end
      guest = create(:user, tenant: tenant, role: "member")
      within(tenant) { create(:site_membership, site: site, user: guest, role: "guest") }
      actions = [ { "id" => "abrir", "title" => "Abrir", "point_id" => gate.id, "command" => "on" }, { "id" => "nada", "title" => "Agora não" } ]
      n = within(tenant) { Notification.create!(kind: "aviso", title: "Portão", data: { "site_id" => site.id, "alert_id" => alert.id, "actions" => actions }) }

      ActsAsTenant.current_tenant = nil # require_tenant: Point e Alert levantariam NoTenantSet sem o with_tenant do payload
      msg = described_class.payload(Push::Message.new(n, owner))
      expect(msg["alert_id"]).to eq(alert.id)
      expect(msg["actions"].map { |a| a["id"] }).to eq(%w[abrir nada])
      expect(msg["actions"].first.values_at("confirm", "confirm_title")).to all(be_present)
      expect(msg["actions"].last.values_at("confirm", "confirm_title")).to eq([ nil, nil ])
      expect(described_class.payload(Push::Message.new(n, guest))["actions"].map { |a| a["id"] }).to eq(%w[nada])
      expect(ActsAsTenant.current_tenant).to be_nil
    end
  end

  describe "câmera ao vivo no cartão (minha-automacao-app#39)" do
    let(:cam) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "DVR", driver: "virtual"), key: "cam.portao", name: "Portão", capability: "stream") } }

    def last_tv(device = tv) = broadcasts("tv:#{device.id}").map { |m| JSON.parse(m) }.last

    it "leva point_id, nome e open_s quando o ponto é stream e a pessoa tem papel no local" do
      notify("Campainha", tag: "campainha", tv_camera: cam.id, tv_camera_s: 45)
      expect(last_tv["camera"]).to eq("point_id" => cam.id, "name" => "Portão", "open_s" => 45)
      notify("Sem tempo", tv_camera: cam.id)
      expect(last_tv.dig("camera", "open_s")).to eq(30)
    end

    it "câmera removida ou ponto sem stream: o aviso sai igual ao da parte 1, sem camera" do
      notify("Removida", tv_camera: SecureRandom.uuid)
      expect(last_tv).to include("title" => "Removida")
      expect(last_tv).not_to have_key("camera")
      luz = within(tenant) { create(:point, site: site, device: cam.device, key: "luz", name: "Luz") }
      notify("Luz", tv_camera: luz.id)
      expect(last_tv).to include("title" => "Luz")
      expect(last_tv).not_to have_key("camera")
    end

    it "pessoa sem papel no local da câmera não recebe a câmera; com qualquer papel, recebe" do
      member_tv = member.device_tokens.create!(token: "inst-tv-3", platform: "tv")
      notify("Do membro", user: member, tv_camera: cam.id)
      expect(last_tv(member_tv)).to include("title" => "Do membro")
      expect(last_tv(member_tv)).not_to have_key("camera")
      within(tenant) { create(:site_membership, site: site, user: member, role: "guest") }
      notify("Do membro 2", user: member, tv_camera: cam.id)
      expect(last_tv(member_tv).dig("camera", "point_id")).to eq(cam.id)
    end

    it "o reenvio do crítico não leva camera" do
      n = notify("Vazamento", priority: "critical", tv_camera: cam.id)
      expect(last_tv.dig("camera", "point_id")).to eq(cam.id)
      perform_enqueued_jobs(only: SendPushJob) { Notifications::Repeat.run(n.id, n.reload.data["repeat"]) }
      expect(broadcasts("tv:#{tv.id}").size).to eq(2)
      expect(last_tv).to include("title" => "Vazamento", "priority" => "critical")
      expect(last_tv).not_to have_key("camera")
    end
  end
end
