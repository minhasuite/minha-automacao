require "rails_helper"

# issues#306: renomear na Alexa o aparelho da ponte Matter quando o nome muda
# no MA. Tudo com WebMock: nenhum spec fala com a Amazon de verdade.
RSpec.describe Alexa::BridgeRename do
  include ActiveJob::TestHelper

  let(:tenant) { create(:tenant) }
  let(:site) { create(:site, name: "Casa") }
  let(:base) { "https://alexa.amazon.com.br" }
  let(:integration) do
    site.integrations.create!(driver: "alexa", name: "Alexa", status: "ok", settings: { "host" => "alexa.amazon.com.br" },
                              credentials: { "cookies" => { "session-id" => "S1", "csrf" => "C1" }, "refresh_token" => "R1" }.to_json)
  end
  let(:device) { create(:device, site: site, name: "Interruptor", driver: "virtual") }
  let!(:luz) { create(:point, device: device, site: site, name: "Luz da sala", capability: "onoff", writable: true, value: false) }
  let!(:exposure) { BridgeExposure.create!(site: site, point: luz, bridge: "matter", name: "Sala") }
  let(:appliance_id) { "AAA_SonarCloudService_luz" }
  let(:rename_url) { "#{base}/api/phoenix/appliance/#{appliance_id}" }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def phoenix(serial = luz.id.to_s)
    detail = { "locationDetails" => { "Default" => { "amazonBridgeDetails" => { "amazonBridgeDetails" => { "Matter" => { "applianceDetails" => { "applianceDetails" => {
      appliance_id => { "applianceId" => appliance_id, "entityId" => "E1", "friendlyName" => "Sala",
                        "additionalApplianceDetails" => { "additionalApplianceDetails" => { "serialNumber" => serial } } },
      "OUTRO" => { "applianceId" => "OUTRO", "friendlyName" => "Tomada", "additionalApplianceDetails" => { "serialNumber" => "XYZ" } }
    } } } } } } } }
    { "networkDetail" => detail.to_json }.to_json
  end

  def stub_list(serial = luz.id.to_s) = stub_request(:get, "#{base}/api/phoenix").to_return(body: phoenix(serial))
  def stub_rename(name, status: 200) = stub_request(:put, rename_url).with(headers: { "csrf" => "C1" }, body: { "applianceId" => appliance_id, "entityId" => "E1", "friendlyName" => name }.to_json).to_return(status: status, body: "{}")
  def state = exposure.reload.alexa_name
  def rename_jobs = enqueued_jobs.select { |j| j["job_class"] == "AlexaBridgeRenameJob" }

  describe "gatilho (callbacks)" do
    before { integration }

    it "nome da exposição mudou: marca pendente e enfileira, sem chamar a Alexa" do
      exposure.update!(name: "Sala de estar")
      expect(rename_jobs.size).to eq(1)
      expect(state).to include("status" => "pending")
      expect(WebMock).not_to have_requested(:any, /amazon/)
    end

    it "nome do ponto sem nome próprio na exposição também dispara; com nome próprio, não" do
      exposure.update!(name: nil)
      clear_enqueued_jobs
      luz.update!(name: "Luz principal")
      expect(rename_jobs.size).to eq(1)

      exposure.update!(name: "Sala")
      clear_enqueued_jobs
      luz.update!(name: "Luz nova")
      expect(rename_jobs).to be_empty
    end

    it "nome igual (salvar sem trocar, espaço a mais ou nome próprio igual ao do ponto) não enfileira" do
      exposure.update!(name: "  Sala  ")
      exposure.update!(name: "Sala")
      luz.update!(name: "Luz da sala ")
      exposure.update!(name: nil)
      clear_enqueued_jobs
      exposure.update!(name: "Luz da sala")
      expect(rename_jobs).to be_empty
    end

    it "criar ou tirar uma exposição não renomeia" do
      clear_enqueued_jobs
      outra = create(:point, device: device, site: site, name: "Abajur", capability: "onoff", writable: true, value: false)
      BridgeExposure.create!(site: site, point: outra, bridge: "matter", name: "Abajur").destroy!
      expect(rename_jobs).to be_empty
    end

    it "sem conta Alexa ou com a conta com erro de credencial: nem enfileira e mostra a dica de renomear no app" do
      integration.destroy!
      exposure.update!(name: "Sala 2")
      expect(rename_jobs).to be_empty
      expect(state).to include("status" => "manual", "reason" => "no_account")

      bad = site.integrations.create!(driver: "alexa", name: "Alexa", status: "error", credentials: { "cookies" => { "a" => "b" } }.to_json)
      bad.error!(Integrations.auth(Integrations::Error.new("sessão")))
      exposure.update!(name: "Sala 3")
      expect(rename_jobs).to be_empty
      expect(state).to include("status" => "manual", "reason" => "account_error")
      expect(WebMock).not_to have_requested(:any, /amazon/)
    end
  end

  describe AlexaBridgeRenameJob do
    before { integration }

    def run = described_class.perform_now(exposure.id)

    it "renomeia o aparelho casado com o nome publicado (cortado em 32) e grava ok" do
      exposure.update_columns(name: "Luz da sala de estar perto da janela grande")
      stub_list
      put = stub_rename("Luz da sala de estar perto da ja")
      run
      expect(put).to have_been_requested.once
      expect(state).to include("status" => "ok", "sent" => "Luz da sala de estar perto da ja")
      expect(state.to_json).not_to include("S1", "C1", "R1")
    end

    it "usa o nome do ponto quando a exposição não tem nome próprio" do
      exposure.update_columns(name: nil)
      stub_list
      put = stub_rename("Luz da sala")
      run
      expect(put).to have_been_requested.once
    end

    it "trocas seguidas mandam só o último nome, e o que já foi aceito não sai de novo" do
      stub_list
      exposure.update!(name: "Sala A")
      exposure.update!(name: "Sala B")
      put = stub_rename("Sala B")
      expect(rename_jobs.size).to eq(2)
      perform_enqueued_jobs
      expect(put).to have_been_requested.once
      expect(WebMock).to have_requested(:put, rename_url).once
      expect(state).to include("status" => "ok", "sent" => "Sala B")
    end

    it "aparelho que a Alexa ainda não achou: nenhuma escrita sai e pede para renomear no app" do
      stub_list("OUTRO-SERIAL")
      run
      expect(WebMock).not_to have_requested(:put, /amazon/)
      expect(state).to include("status" => "manual", "reason" => "not_found")
    end

    it "conta com erro na hora de rodar: sai sem rede" do
      integration.error!(Integrations.auth(Integrations::Error.new("sessão")))
      run
      expect(WebMock).not_to have_requested(:any, /amazon/)
      expect(state).to include("status" => "manual", "reason" => "account_error")
    end

    it "401 renova a sessão uma vez e repete" do
      stub_list
      put = stub_request(:put, rename_url).to_return({ status: 401 }, { status: 200, body: "{}" })
      renew = stub_request(:post, "https://www.amazon.com.br/ap/exchangetoken/cookies")
              .to_return(body: { response: { tokens: { cookies: { ".amazon.com.br" => [ { "Name" => "session-id", "Value" => "S2" }, { "Name" => "csrf", "Value" => "C2" } ] } } } }.to_json)
      run
      expect(renew).to have_been_requested.once
      expect(put).to have_been_requested.twice
      expect(state).to include("status" => "ok")
    end

    it "429 e 5xx tentam de novo pelo Transient, com o Retry-After" do
      stub_list
      stub_request(:put, rename_url).to_return(status: 429, headers: { "Retry-After" => "7" })
      run
      expect(state).to include("status" => "pending")
      job = rename_jobs.last
      expect(job["arguments"]).to eq([ exposure.id, 2 ])
      expect(job["scheduled_at"].to_time).to be_within(3.seconds).of(7.seconds.from_now)

      clear_enqueued_jobs
      stub_request(:put, rename_url).to_return(status: 503)
      described_class.perform_now(exposure.id, 3)
      expect(rename_jobs.size).to eq(1)
      clear_enqueued_jobs
      described_class.perform_now(exposure.id, 4) # acabaram as tentativas
      expect(rename_jobs).to be_empty
      expect(state).to include("status" => "error")
    end

    it "400/404 (o caminho mudou) grava erro sem tentar de novo e não desfaz o nome no MA" do
      [ 404, 400 ].each do |code|
        WebMock.reset!
        stub_list
        stub_rename("Sala", status: code)
        clear_enqueued_jobs
        run
        expect(rename_jobs).to be_empty
        expect(state).to include("status" => "error", "reason" => "A Alexa respondeu #{code}.")
        expect(exposure.reload.name).to eq("Sala")
        expect(integration.reload.auth_error?).to be(false)
      end
    end

    it "na sombra a renomeação é segurada e registrada: nada sai e não fica ok" do
      site.update!(shadow: true)
      run
      expect(WebMock).not_to have_requested(:any, /amazon/)
      expect(ShadowAction.where(site_id: site.id, action: "blocked").pluck(:title)).to include(a_string_including("Renomear na Alexa"))
      expect(state).to include("status" => "manual", "reason" => "shadow")
    end

    it "exposição que sumiu: nada a fazer" do
      id = exposure.id
      exposure.destroy!
      expect { described_class.perform_now(id) }.not_to raise_error
    end
  end
end
