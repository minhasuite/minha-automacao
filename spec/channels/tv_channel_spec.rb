require "rails_helper"

# Avisos na tela da TV (minha-automacao-app#30): a TV assina o stream só do aparelho dela.
RSpec.describe TvChannel, type: :channel do
  let(:user) { create(:user, role: "owner") }
  let(:other) { create(:user, tenant: user.tenant, role: "admin") }
  let!(:tv) { user.device_tokens.create!(token: "inst-tv-1", platform: "tv") }

  it "assina o stream do aparelho da pessoa" do
    stub_connection current_user: user
    subscribe(token: "inst-tv-1")
    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_from("tv:#{tv.id}")
  end

  it "recusa aparelho de outra pessoa, celular e token vazio" do
    stub_connection current_user: other
    subscribe(token: "inst-tv-1")
    expect(subscription).to be_rejected

    user.device_tokens.create!(token: "fcm-1", platform: "android")
    stub_connection current_user: user
    subscribe(token: "fcm-1")
    expect(subscription).to be_rejected
    subscribe(token: "")
    expect(subscription).to be_rejected
  end

  it "pessoa desativada ou aparelho reatribuído para o stream no recheck" do
    stub_connection current_user: user
    subscribe(token: "inst-tv-1")
    user.update_columns(disabled_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    subscription.recheck_access!
    expect(subscription).not_to have_streams

    user.update_columns(disabled_at: nil) # rubocop:disable Rails/SkipsModelValidations
    subscribe(token: "inst-tv-1")
    expect(subscription).to have_stream_from("tv:#{tv.id}")
    tv.update!(user: other)
    subscription.recheck_access!
    expect(subscription).not_to have_streams
  end
end
