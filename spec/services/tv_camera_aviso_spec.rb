require "rails_helper"

# Câmera ao vivo na TV (minha-automacao-app#39): a ação "Avisar" ganha "Na TV,
# abrir a câmera ao vivo" (`tv_camera`) e "Tempo aberta (s)" (`tv_camera_s`, 10 a
# 120, padrão 30). O Push::Tv lê os dois do `data` do aviso (spec/services/push_tv_spec.rb).
RSpec.describe "Avisar: câmera ao vivo na TV" do
  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:cam) { within(tenant) { create(:point, site: site, device: create(:device, site: site, name: "DVR", driver: "virtual"), key: "cam.portao", name: "Portão", capability: "stream") } }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def errors(node) = Automations::Dsl.errors({ "triggers" => [ { "type" => "manual" } ], "actions" => [ { "type" => "notify", "title" => "x" }.merge(node) ] }, site).join(" | ")

  # O id é uuid: o último pela data.
  def latest = Notification.order(:created_at).last

  def build(node)
    a = Automation.create!(site: site, name: "Campainha #{SecureRandom.hex(3)}", mode: "single")
    a.publish!({ "triggers" => [ { "type" => "manual" } ], "actions" => [ { "type" => "notify", "channels" => [ "in_app" ], "title" => "Campainha" }.merge(node) ] })
    a.update!(enabled: true)
    a
  end

  it "os campos vêm do plugin, para os editores da web e do app" do
    names = Automations::Dsl.spec(:actions, "notify").fields.map(&:name)
    expect(names).to include("camera", "tv_camera", "tv_camera_s")
    expect(Automations::Dsl.spec(:actions, "notify").fields.find { |f| f.name == "tv_camera_s" }.kind).to eq(:number)
  end

  it "o tempo aberta vai de 10 a 120 s; vazio usa o padrão" do
    expect(errors("tv_camera" => cam.id, "tv_camera_s" => 9)).to include("de 10 a 120 s")
    expect(errors("tv_camera" => cam.id, "tv_camera_s" => 10)).to eq("")
    expect(errors("tv_camera" => cam.id, "tv_camera_s" => 120)).to eq("")
    expect(errors("tv_camera" => cam.id, "tv_camera_s" => 121)).to include("de 10 a 120 s")
    expect(errors("tv_camera" => cam.id)).to eq("")
  end

  it "o texto da recusa vem no idioma" do
    expect(I18n.with_locale(:en) { errors("tv_camera_s" => 9) }).to include("from 10 to 120 s")
    expect(I18n.with_locale(:es) { errors("tv_camera_s" => 121) }).to include("de 10 a 120 s")
  end

  it "grava tv_camera (id do ponto) e tv_camera_s (padrão 30) no aviso" do
    owner
    build("tv_camera" => cam.id, "tv_camera_s" => 45).fire!({ "type" => "manual" })
    expect(latest.data).to include("tv_camera" => cam.id, "tv_camera_s" => 45)
    build("tv_camera" => cam.key).fire!({ "type" => "manual" })
    expect(latest.data).to include("tv_camera" => cam.id, "tv_camera_s" => 30)
  end

  it "sem tv_camera, o aviso não leva os campos" do
    owner
    build("tv_camera_s" => 45).fire!({ "type" => "manual" })
    expect(latest.data.keys).not_to include("tv_camera", "tv_camera_s")
  end

  it "ponto removido: o aviso sai sem câmera e o trace diz" do
    owner
    a = build("tv_camera" => cam.id)
    cam.destroy!
    run = a.fire!({ "type" => "manual" })
    expect(latest.data).not_to have_key("tv_camera")
    expect(run.steps.last["detail"]).to include("câmera da TV removida")
  end

  it "com \"só apagar\" os dois campos são ignorados" do
    data = Automations::ActionTypes::NotifyAction.tv_camera(nil, { "clear" => true, "tag" => "t", "tv_camera" => cam.id })
    expect(data).to eq({})
  end
end
