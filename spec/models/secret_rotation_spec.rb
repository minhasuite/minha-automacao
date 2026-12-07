require "rails_helper"

# Cofre de segredos (issues#146): `secret_rotated_at` só muda quando o segredo muda.
RSpec.describe SecretRotation do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site) } }
  let(:t0) { Time.zone.parse("2026-12-01 10:00") }

  around { |ex| travel_to(t0) { ex.run } }

  it "aparelho: grava a hora quando a credencial muda, e só então" do
    device = within(tenant) { create(:device, site: site, driver: "tuya_local", credential: "0123456789abcdef") }
    expect(device.secret_rotated_at).to be_nil # nula = idade pela criação

    travel 1.day
    within(tenant) { device.update!(name: "Outro nome", address: { "host" => "10.0.0.2" }) }
    expect(device.reload.secret_rotated_at).to be_nil

    within(tenant) { device.update!(credential: "0123456789abcdef") } # mesmo valor
    expect(device.reload.secret_rotated_at).to be_nil

    within(tenant) { device.update!(credential: "fedcba9876543210") }
    expect(device.reload.secret_rotated_at).to be_within(1.second).of(t0 + 1.day)
  end

  it "integração: muda com as credenciais (Reconfigurar, varredura), não com o resto" do
    integration = within(tenant) { Integration.create!(site: site, name: "Conta", driver: Integrations.drivers.first, credentials: "a" * 20) }
    travel 2.days
    within(tenant) { integration.update!(name: "Conta 2", status: "ok") }
    expect(integration.reload.secret_rotated_at).to be_nil
    within(tenant) { integration.update!(credentials: "b" * 20) }
    expect(integration.reload.secret_rotated_at).to be_within(1.second).of(t0 + 2.days)
  end

  it "conta de IA: muda com a chave, não com o modelo" do
    account = within(tenant) { AiAccount.create!(provider: Ai.providers.first.key, api_key: "sk-antiga-1234567890") }
    travel 3.days
    within(tenant) { account.update!(model: "outro") }
    expect(account.reload.secret_rotated_at).to be_nil
    within(tenant) { account.update!(api_key: "sk-nova-0987654321") }
    expect(account.reload.secret_rotated_at).to be_within(1.second).of(t0 + 3.days)
  end
end
