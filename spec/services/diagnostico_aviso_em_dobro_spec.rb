require "rails_helper"

# Saúde dos aparelhos, "Aviso em dobro" (issues#120, docs/saude-aparelhos.md): aviso e alerta sem espera no
# mesmo ponto disparam na mesma mudança. Alerta com espera é outro caso e não conta.
RSpec.describe "Saúde dos aparelhos: aviso em dobro (Diagnostics::Rules::DoubleNotice)" do
  let(:tenant) { create(:tenant) }
  let!(:site) { within(tenant) { create(:site, name: "Teste Casa") } }
  let(:device) { within(tenant) { create(:device, site: site, name: "Portão", driver: "virtual", status: "online", last_seen_at: Time.current) } }
  let(:gate) { within(tenant) { create(:point, device: device, site: site, name: "Portão", capability: "contact", data_type: "bool", value: false) } }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def findings = Diagnostics.run(site).select { |f| f.rule.key == "double_notice" }
  def alert!(**attrs) = AlertRule.create!({ point: gate, name: "ALERTA portão", operator: "eq", value: true, escalation: [] }.merge(attrs))

  it "aponta aviso de qualquer mudança e alerta sem espera no mesmo ponto, com os dois nomes e o caminho do cadastro" do
    NotifyRule.create!(point: gate, channels: %w[in_app])
    alert!
    f = findings.sole
    expect(f.severity).to eq("info")
    expect(f.detail).to eq("Aviso \"Portão: Fechado\" e alerta \"ALERTA portão\"")
    expect(f.fixes).to eq(%w[open_rules])
    expect(Diagnostics.fix("open_rules").url(f)).to eq("/locais/#{site.id}/automacao")
    expect(Diagnostics.problems([ f ])).to be_empty # informação: não pesa na Saúde
  end

  it "aviso com valor só conta se o valor satisfaz o alerta" do
    NotifyRule.create!(point: gate, channels: %w[in_app], to_value: false)
    alert!
    expect(findings).to be_empty
    NotifyRule.create!(point: gate, channels: %w[in_app], to_value: true)
    expect(findings.size).to eq(1)
  end

  it "alerta com espera, regra desligada ou em outro ponto não contam" do
    NotifyRule.create!(point: gate, channels: %w[in_app])
    alert!(for_s: 300)
    alert!(enabled: false)
    other = within(tenant) { create(:point, device: device, site: site, key: "portao.outro", name: "Outro", capability: "contact", data_type: "bool", value: false) }
    AlertRule.create!(point: other, name: "Outro", operator: "eq", value: true, escalation: [])
    expect(findings).to be_empty
  end
end
