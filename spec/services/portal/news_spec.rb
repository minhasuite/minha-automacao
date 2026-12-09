require "rails_helper"

# issues#166: novidades do manifesto do site (www.minhasuite.com/automacao/videos.json).
RSpec.describe Portal::News do
  let(:user) { create(:user) }
  let(:novidades) do
    [ { slug: "a", titulo: "A", resumo: "Frase A.", data: "2026-11-11", plataforma: "web", video: "https://x/a.mp4", miniatura: "https://x/a.jpg" },
      { slug: "b", titulo: "B", data: "2026-11-15", plataforma: "web", video: "https://x/b.mp4" },
      { slug: "app", titulo: "App", data: "2026-11-15", plataforma: "app", video: "https://x/app.mp4" },
      { slug: "dono", titulo: "Instalação", data: "2026-11-16", plataforma: "web", papeis: %w[owner admin], video: "https://x/d.mp4" },
      { slug: "todas", titulo: "Em todo lugar", data: "2026-11-16", plataforma: "todas", video: "https://x/t.mp4" },
      { slug: "rascunho", data: "2026-11-17" },
      { slug: "sem-data", data: "amanhã", video: "https://x/s.mp4" },
      { titulo: "Sem slug", data: "2026-11-17", video: "https://x/n.mp4" } ]
  end

  before { stub_portal_manifest(novidades) }

  it "lê só as publicadas (com vídeo, slug e data válida), da mais nova para a mais antiga" do
    expect(described_class.items.map(&:id)).to eq(%w[dono todas b app a])
    expect(described_class.items.last.as_json).to eq(id: "a", title: "A", summary: "Frase A.", date: "2026-11-11", platform: "web",
                                                     video_url: "https://x/a.mp4", thumbnail_url: "https://x/a.jpg", page_url: nil)
    expect(described_class.learn_url).to eq("https://www.minhasuite.com/automacao/aprenda/")
    expect(described_class.news_url).to eq("https://www.minhasuite.com/automacao/novidades/")
  end

  it "PORTAL_URL troca o endereço do portal" do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("PORTAL_URL", anything).and_return("https://site.exemplo/")
    expect(described_class.manifest_url).to eq("https://site.exemplo/automacao/videos.json")
  end

  it "filtra pela plataforma (todas = as duas) e pelo papel da conta (sem papéis = todos)" do
    user.update_columns(created_at: Time.zone.parse("2026-11-01"))
    ids = ->(platform) { described_class.unseen(user.reload, platform:).map(&:id) }
    expect(ids.call("web")).to eq(%w[dono todas b a])
    expect(ids.call("app")).to eq(%w[todas app])
    user.update_columns(role: "member")
    expect(ids.call("web")).to eq(%w[todas b a])
    expect(described_class.platform("desktop")).to eq("app")
  end

  it "conta nova não ganha o histórico; o visto até antigo segue como base" do
    user.update_columns(created_at: Time.zone.parse("2026-11-15 10:00"), news_seen_on: nil)
    expect(described_class.unseen(user, platform: "web").map(&:id)).to eq(%w[dono todas])
    user.update_columns(created_at: Time.zone.parse("2026-11-01"), news_seen_on: Date.new(2026, 11, 11))
    expect(described_class.unseen_for(user, platform: "web")).to eq(3)
  end

  it "modal: até 3 e o resto em more; fechar marca; publicada mais tarde no mesmo dia ainda aparece" do
    user.update_columns(created_at: Time.zone.parse("2026-11-01"))
    d = described_class.dialog_for(user, platform: "web")
    expect(d[:items].map(&:id)).to eq(%w[dono todas b])
    expect(d).to include(more: 1, total: 4, all_url: "https://www.minhasuite.com/automacao/novidades/")
    described_class.mark_dialog_seen!(user, platform: "web")
    expect(user.reload.news_seen_ids).to contain_exactly("dono", "todas", "b", "a")
    expect(described_class.unseen(user, platform: "app").map(&:id)).to eq(%w[app])
    stub_portal_manifest(novidades + [ { slug: "tarde", data: "2026-11-16", plataforma: "web", video: "https://x/t2.mp4" } ])
    expect(described_class.unseen(user, platform: "web").map(&:id)).to eq(%w[tarde])
  end

  it "a página Novidades marca todas e poda o que saiu do manifesto; site fora do ar não apaga os vistos" do
    user.update_columns(created_at: Time.zone.parse("2026-11-01"), news_seen_ids: %w[sumiu])
    described_class.mark_seen!(user)
    expect(user.reload.news_seen_ids).to contain_exactly("a", "b", "app", "dono", "todas")
    stub_portal_manifest(status: 503)
    expect(described_class.items).to eq([])
    described_class.remember!(user, %w[nova])
    expect(user.reload.news_seen_ids).to include("a", "nova")
  end

  it "site fora do ar (500 ou timeout): lista vazia, só um aviso no log" do
    allow(Rails.logger).to receive(:warn)
    stub_portal_manifest(status: 500)
    expect(described_class.items).to eq([])
    expect(Rails.logger).to have_received(:warn).with(/\[portal\] manifesto indisponível .*HTTP 500/)
    stub_request(:get, PortalStub::MANIFEST).to_timeout
    expect(described_class.dialog_for(user, platform: "web")).to include(items: [], total: 0)
    expect(described_class.summary_for(user)).to include(news_url: nil, unseen_news: 0)
    stub_request(:get, PortalStub::MANIFEST).to_return(status: 200, body: "{quebrado")
    expect(described_class.items).to eq([])
    expect(Rails.logger).to have_received(:warn).with(/\[portal\] manifesto indisponível/).at_least(:twice)
  end

  it "guarda o resumo no cache e não chama o site a cada página" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    3.times { described_class.items }
    expect(a_request(:get, PortalStub::MANIFEST)).to have_been_made.once
  end

  it "a falha também fica no cache (5 min): o site fora do ar não atrasa cada página" do
    store = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(store)
    stub_request(:get, PortalStub::MANIFEST).to_timeout
    3.times { described_class.items }
    expect(a_request(:get, PortalStub::MANIFEST)).to have_been_made.once
    travel(6.minutes) do
      described_class.items
      expect(a_request(:get, PortalStub::MANIFEST)).to have_been_made.twice
    end
  end

  it "MA_OFFLINE=1: não busca nada e a lista fica vazia" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("MA_OFFLINE").and_return("1")
    expect(described_class.items).to eq([])
    expect(described_class.summary_for(user)).to include(news_url: nil, unseen_news: 0)
    expect(a_request(:get, PortalStub::MANIFEST)).not_to have_been_made
  end
end
