require "rails_helper"

# Caixa da Minha Eva (minhasuite/issues#328): alertas abertos e avisos com botões vão como itens
# (POST /api/v1/caixa/itens) e saem quando resolvidos. WebMock em tudo: nada sai para a Eva de verdade.
RSpec.describe EvaInboxJob do
  include ActiveJob::TestHelper

  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:member) { create(:user, tenant: tenant, role: "member") }
  let(:site) { within(tenant) { create(:site) } }
  let(:point) { within(tenant) { create(:point, device: create(:device, site: site)) } }
  let(:url) { "https://eva.minhasuite.com/api/v1/caixa/itens" }
  let!(:eva) { link_eva(owner) }

  around { |ex| within(tenant) { ex.run } }

  before do
    allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ])
    stub_request(:post, url).to_return(status: 201, body: { data: { status: "criado" } }.to_json)
  end

  def link_eva(user, chave: "eva_CHAVE")
    within(tenant) do
      site.integrations.create!(driver: "eva", name: "Minha Eva", status: "ok", poll_s: 0, settings: { "user_id" => user.id },
                                credentials: { "chave" => chave, "conta" => "c-1" }.to_json)
    end
  end

  def sent = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.select { |r| r.uri.path == "/api/v1/caixa/itens" }.map { |r| JSON.parse(r.body) }

  def notification(**opts)
    Notification.create!({ kind: "aviso", title: "Portão aberto", body: "Há 10 min", user: owner,
                           data: { "site_id" => site.id, "actions" => [ { "id" => "fechar", "title" => "Fechar" } ] } }.merge(opts))
  end

  def open_alert
    rule = AlertRule.create!(site: site, point: point, name: "Freezer quente", operator: "eq", value: true, severity: "warning")
    Alert.create!(site: site, alert_rule: rule, point: point, opened_at: 5.minutes.ago)
  end

  describe "alerta" do
    it "abrir: só o item, com a chave da instalação, sem corpo nem ponto" do
      perform_enqueued_jobs { open_alert }
      body = sent.sole
      expect(body.keys).to contain_exactly("chave", "acao", "titulo", "tipo", "criado_em")
      expect(body).to include("chave" => "alerta:#{Alert.last.id}", "acao" => "abrir", "titulo" => "Freezer quente", "tipo" => "alerta")
      expect(WebMock).to have_requested(:post, url).with(headers: { "X-Api-Key" => "eva_CHAVE" })
    end

    it "ciente e resolvido mandam resolver (o gancho é no model)" do
      alert = perform_enqueued_jobs { open_alert }
      perform_enqueued_jobs { alert.ack!(owner) }
      expect(sent.last).to eq("chave" => "alerta:#{alert.id}", "acao" => "resolver", "criado_em" => alert.opened_at.iso8601)
      other = perform_enqueued_jobs { open_alert }
      perform_enqueued_jobs { other.resolve! }
      expect(sent.last).to include("chave" => "alerta:#{other.id}", "acao" => "resolver")
    end

    it "local em que o dono não tem papel: não manda" do
      eva.update!(settings: { "user_id" => member.id })
      perform_enqueued_jobs { open_alert }
      expect(sent).to be_empty
    end

    it "local em sombra: não chama a Eva" do
      site.update!(shadow: true)
      perform_enqueued_jobs { open_alert }
      expect(WebMock).not_to have_requested(:post, url)
    end
  end

  describe "aviso" do
    it "com botões: abre; o mesmo aviso de novo usa a mesma chave (sem duplicar do lado de cá)" do
      n = perform_enqueued_jobs { notification }
      perform_enqueued_jobs { n.update!(title: "Portão aberto há 20 min") }
      expect(sent.map { |b| [ b["chave"], b["acao"], b["titulo"] ] })
        .to eq([ [ "aviso:#{n.id}", "abrir", "Portão aberto" ], [ "aviso:#{n.id}", "abrir", "Portão aberto há 20 min" ] ])
      expect(sent.first).not_to have_key("texto")
    end

    it "sem botões não entra; só marcar lido não manda nada" do
      perform_enqueued_jobs { notification(data: { "site_id" => site.id }) }
      expect(sent).to be_empty
      n = perform_enqueued_jobs { notification }
      perform_enqueued_jobs { n.mark_read! }
      expect(sent.size).to eq(1)
    end

    it "respondido, arquivado e desarquivado (que reabre com a hora da mudança)" do
      n = perform_enqueued_jobs { notification }
      perform_enqueued_jobs { n.respond!("fechar", owner) }
      expect(sent.last).to include("chave" => "aviso:#{n.id}", "acao" => "resolver")

      m = perform_enqueued_jobs { notification }
      perform_enqueued_jobs { m.archive! }
      expect(sent.last).to include("chave" => "aviso:#{m.id}", "acao" => "resolver")
      travel 1.minute do
        perform_enqueued_jobs { m.unarchive! }
      end
      expect(sent.last).to include("chave" => "aviso:#{m.id}", "acao" => "abrir")
      expect(Time.iso8601(sent.last["criado_em"])).to be > m.created_at
    end

    it "avaliação: avaliado sem botão próprio restante resolve; com botão próprio pendente segue aberto" do
      n = perform_enqueued_jobs { notification(data: { "site_id" => site.id, "evaluate" => true }) }
      expect(sent.last).to include("acao" => "abrir")
      perform_enqueued_jobs { n.evaluate!(Notification::EVAL_OK, owner) }
      expect(sent.last).to include("chave" => "aviso:#{n.id}", "acao" => "resolver")

      both = perform_enqueued_jobs { notification(data: { "site_id" => site.id, "evaluate" => true, "actions" => [ { "id" => "a", "title" => "A" } ] }) }
      perform_enqueued_jobs { both.evaluate!(Notification::EVAL_FALSE, owner) }
      expect(sent.last).to include("chave" => "aviso:#{both.id}", "acao" => "abrir")
    end

    it "aviso de outra pessoa fica fora; aviso sem pessoa entra se o dono é admin" do
      perform_enqueued_jobs { notification(user: member) }
      expect(sent).to be_empty
      perform_enqueued_jobs { notification(user: nil) }
      expect(sent.size).to eq(1)
    end
  end

  it "sem Eva ligada: não chama nada" do
    eva.destroy!
    perform_enqueued_jobs { open_alert }
    expect(WebMock).not_to have_requested(:post, url)
  end

  it "401: marca a credencial e não tenta de novo; os próximos nem chamam" do
    stub_request(:post, url).to_return(status: 401)
    perform_enqueued_jobs { open_alert }
    expect(WebMock).to have_requested(:post, url).once
    expect(eva.reload).to be_auth_error
    perform_enqueued_jobs { open_alert }
    expect(WebMock).to have_requested(:post, url).once
  end

  it "5xx e rede: tenta de novo com espera crescente" do
    stub_request(:post, url).to_return(status: 503)
    alert = open_alert
    clear_enqueued_jobs
    described_class.perform_now(eva.id, "alerta", alert.id)
    expect(described_class).to have_been_enqueued.with(eva.id, "alerta", alert.id)
    stub_request(:post, url).to_timeout
    expect { described_class.perform_now(eva.id, "alerta", alert.id) }.not_to raise_error
  end

  it "usa 3 s de conexão e 5 s de leitura" do
    alert = open_alert
    expect(SafeHttp).to receive(:request).with("POST", url, hash_including(open_timeout: 3, timeout: 5)).and_call_original
    described_class.perform_now(eva.id, "alerta", alert.id)
  end

  it "registro apagado sai da Caixa" do
    described_class.perform_now(eva.id, "aviso", 999_999)
    expect(sent.sole).to eq("chave" => "aviso:999999", "acao" => "resolver")
  end
end

RSpec.describe EvaInboxSyncJob do
  include ActiveJob::TestHelper

  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner") }
  let(:member) { create(:user, tenant: tenant, role: "member") }
  let(:site) { within(tenant) { create(:site) } }
  let(:url) { "https://eva.minhasuite.com/api/v1/caixa/itens" }

  around { |ex| within(tenant) { ex.run } }

  before do
    allow(SafeHttp).to receive(:lookup).and_return([ "93.184.216.34" ])
    stub_request(:post, url).to_return(status: 200, body: { data: { status: "atualizado" } }.to_json)
    stub_request(:patch, "https://eva.minhasuite.com/api/v1/instalacao").to_return(status: 200, body: { data: { conta: "x" } }.to_json)
  end

  def actions = { "site_id" => site.id, "actions" => [ { "id" => "ok", "title" => "Ok" } ] }

  def link_eva(user)
    site.integrations.create!(driver: "eva", name: "Minha Eva", status: "ok", poll_s: 0, settings: { "user_id" => user.id },
                              credentials: { "chave" => "eva_X", "conta" => "c" }.to_json)
  end

  it "sobe os abertos que o dono vê, até 50 dos mais novos, um job por item" do
    eva = link_eva(owner)
    Notification.insert_all!(Array.new(55) do |i|
      { tenant_id: tenant.id, user_id: owner.id, kind: "aviso", title: "A#{i}", data: actions, created_at: i.minutes.ago, updated_at: Time.current }
    end)
    Notification.create!(kind: "aviso", title: "Outra pessoa", user: member, data: actions)
    Notification.create!(kind: "aviso", title: "Arquivado", user: owner, data: actions, archived_at: Time.current)
    Notification.create!(kind: "aviso", title: "Sem botão", user: owner, data: { "site_id" => site.id })
    clear_enqueued_jobs

    described_class.perform_now
    jobs = enqueued_jobs.select { |j| j["job_class"] == "EvaInboxJob" }
    expect(jobs.size).to eq(50)
    expect(jobs.map { |j| j["arguments"].first }.uniq).to eq([ eva.id ])
    titles = Notification.where(id: jobs.map { |j| j["arguments"].third }).pluck(:title)
    expect(titles).to include("A0", "A49")
    expect(titles).not_to include("A50", "Outra pessoa", "Arquivado", "Sem botão")
  end

  it "sem vínculo (sem chave) não chama nada" do
    site.integrations.create!(driver: "eva", name: "Minha Eva", status: "pending", poll_s: 0, settings: { "user_id" => owner.id })
    Notification.create!(kind: "aviso", title: "A", user: owner, data: actions)
    clear_enqueued_jobs
    perform_enqueued_jobs { described_class.perform_now }
    expect(WebMock).not_to have_requested(:post, url)
  end

  it "ao ligar (troca do código) sobe os abertos" do
    Notification.create!(kind: "aviso", title: "A", user: owner, data: actions)
    stub_request(:post, "https://eva.minhasuite.com/api/v1/instalacoes")
      .to_return(status: 201, body: { data: { chave: "eva_NOVA", conta: "c", produto: "minha-automacao" } }.to_json)
    Current.user = owner
    expect { Integrations::EvaPlugin.setup(site, ActionController::Parameters.new(codigo: "ABC234")) }
      .to have_enqueued_job(described_class)
  ensure
    Current.user = nil
  end
end
