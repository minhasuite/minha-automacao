require "rails_helper"

# issues#305: áreas do MA → grupos da Alexa pela API não oficial do app.
# Tudo com WebMock e as fixtures `alexa_phoenix.json`/`alexa_groups.json`:
# nunca a conta real.
RSpec.describe Alexa::GroupsSync do
  include ActiveJob::TestHelper

  let(:tenant) { create(:tenant, settings: { "matter_bridge" => { "enabled" => true } }) }
  let(:site) { create(:site, name: "Casa") }
  let(:base) { "https://alexa.amazon.com.br" }
  let!(:sala) { create(:area, site: site, name: "Sala") }
  let!(:quarto) { create(:area, site: site, name: "Quarto") }
  let(:integration) do
    site.integrations.create!(driver: "alexa", name: "Alexa", status: "ok", settings: { "host" => "alexa.amazon.com.br" },
                              credentials: { "cookies" => { "session-id" => "S1", "csrf" => "C1" } }.to_json)
  end
  let!(:echo) do
    d = create(:device, site: site, area: sala, name: "Echo da sala", driver: "alexa", external_id: "G0C", integration: integration,
                        address: { "device_type" => "A3EH", "customer_id" => "CUST" })
    create(:point, device: d, site: site, name: "Falar", capability: "speaker", history: "none")
    d
  end
  let(:lamp_device) { create(:device, site: site, area: sala, name: "Interruptor", driver: "virtual") }
  let!(:luz_sala) { create(:point, device: lamp_device, site: site, name: "Luz da sala", capability: "onoff", writable: true, value: false) }
  # Área própria do ponto (Point#effective_area_id), não a do aparelho.
  let!(:luz_quarto) { create(:point, device: lamp_device, site: site, area: quarto, name: "Abajur", capability: "onoff", writable: true, value: false) }
  let!(:varanda) { create(:point, device: lamp_device, site: site, area: sala, name: "Luz da varanda", capability: "onoff", writable: true, value: false) }
  let!(:sem_area) do
    d = create(:device, site: site, area: nil, name: "Solto", driver: "virtual")
    create(:point, device: d, site: site, name: "Luz solta", capability: "onoff", writable: true, value: false)
  end

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  before do
    described_class.reset!
    [ luz_sala, luz_quarto, varanda, sem_area ].each { |p| BridgeExposure.create!(site: site, point: p, bridge: "matter", name: p.name) }
  end

  def phoenix
    text = file_fixture("alexa_phoenix.json").read
    { "{{LUZ_SALA}}" => luz_sala.id.to_s[0, 32], "{{LUZ_QUARTO}}" => luz_quarto.id.to_s[0, 32], "{{SEM_AREA}}" => sem_area.id.to_s[0, 32] }
      .each { |k, v| text = text.gsub(k, v) }
    { "networkDetail" => JSON.parse(text).except("_comentario").to_json }
  end

  def groups_json(list = nil) = list ? { "applianceGroups" => list } : JSON.parse(file_fixture("alexa_groups.json").read)

  def stub_reads(groups: nil)
    stub_request(:get, "#{base}/api/phoenix").to_return(body: phoenix.to_json)
    stub_request(:get, "#{base}/api/phoenix/group").to_return(body: groups_json(groups).to_json)
  end

  def gid(name) = "amzn1.HomeAutomation.ApplianceGroup.#{name}"
  def sync = described_class.new(integration.reload)

  describe "cliente (Alexa::Client)" do
    it "lista os aparelhos de casa inteligente (networkDetail aninhado) e os grupos com os membros" do
      stub_reads
      client = Drivers::Alexa.client_for(integration)
      expect(client.appliances.map { |a| a["applianceId"] }).to include("AAA_SonarCloudService_luz_sala", "AlexaBridge_G0C@A3EH_G0C")
      expect(client.groups.first).to include("name" => "sala", "applianceIds" => [ "AAA_SonarCloudService_tomada" ])
    end

    it "cria, renomeia, troca membros e apaga grupo pela mesma sessão (cookie e csrf)" do
      stub_reads
      create = stub_request(:post, "#{base}/api/phoenix/group").with(headers: { "csrf" => "C1" }, body: { "name" => "Sala", "applianceIds" => [ "A" ] }.to_json)
                                                                    .to_return(body: { "groupId" => gid("NOVO") }.to_json)
      put = stub_request(:put, "#{base}/api/phoenix/group/#{ERB::Util.url_encode(gid("SALA"))}")
            .with(headers: { "csrf" => "C1" }, body: hash_including("groupId" => gid("SALA"), "name" => "Sala", "applianceIds" => %w[A B])).to_return(body: "")
      delete = stub_request(:delete, "#{base}/api/phoenix/group/#{ERB::Util.url_encode(gid("X"))}").with(headers: { "csrf" => "C1", "Cookie" => "session-id=S1; csrf=C1" }).to_return(body: "")
      client = Drivers::Alexa.client_for(integration)
      expect(client.create_group("Sala", [ "A" ])).to eq(gid("NOVO"))
      client.update_group({ "groupId" => gid("SALA"), "name" => "sala", "applianceIds" => [] }, name: "Sala", appliance_ids: %w[A B])
      client.delete_group(gid("X"))
      expect([ create, put, delete ]).to all(have_been_requested.once)
    end

    it "grupo criado sem id na resposta: relê a lista pelo nome" do
      stub_request(:post, "#{base}/api/phoenix/group").to_return(body: "")
      stub_request(:get, "#{base}/api/phoenix/group").to_return(body: { "applianceGroups" => [ { "groupId" => gid("Q"), "name" => "Quarto" } ] }.to_json)
      expect(Drivers::Alexa.client_for(integration).create_group("Quarto")).to eq(gid("Q"))
    end
  end

  describe "prévia (só lê)" do
    it "reusa o grupo de mesmo nome (sem caixa nem acento), cria o que falta e lista os não achados e os sem área" do
      stub_reads
      plan = sync.plan
      expect(plan.creates.map { |c| [ c[:name], c[:members].map(&:name) ] }).to eq([ [ "Quarto", [ "Abajur" ] ] ])
      sala_up = plan.updates.sole
      expect(sala_up[:group]["groupId"]).to eq(gid("SALA"))
      expect(sala_up[:rename]).to be_nil # "sala" == "Sala" pelo name_key: reusa sem renomear
      expect(sala_up[:add].map(&:name)).to contain_exactly("Luz da sala", "Echo da sala")
      expect(sala_up[:after]).to contain_exactly("AAA_SonarCloudService_tomada", "AAA_SonarCloudService_luz_sala", "AlexaBridge_G0C@A3EH_G0C")
      expect(plan.not_found.map(&:name)).to eq([ "Luz da varanda" ])
      expect(plan.no_area.map(&:name)).to eq([ "Luz solta" ])
      expect(plan.deletes + plan.unlinks).to be_empty
      expect(a_request(:any, /alexa/).with { |r| r.method != :get }).not_to have_been_made
      expect(integration.reload.settings["groups"]).to be_nil
    end

    it "área sem ponto exposto e sem Echo não vira grupo" do
      create(:area, site: site, name: "Garagem")
      stub_reads
      expect(sync.plan.creates.map { |c| c[:name] }).not_to include("Garagem")
    end
  end

  describe "aplicar" do
    let!(:post_quarto) { stub_request(:post, "#{base}/api/phoenix/group").to_return(body: { "groupId" => gid("QUARTO") }.to_json) }
    let!(:put_any) { stub_request(:put, %r{#{base}/api/phoenix/group/}).to_return(body: "") }
    let!(:delete_any) { stub_request(:delete, %r{#{base}/api/phoenix/group/}).to_return(body: "") }

    it "cria e atualiza, grava o vínculo com created_by_ma, a última vez, a auditoria (sem cookie) e deixa a integração ok" do
      stub_reads
      integration.update_columns(status: "error", last_error: "x")
      counts = sync.apply!(source: "manual")
      expect(counts).to include(created: 1, added: 3, removed: 0, deleted: 0, not_found: 1, no_area: 1)
      expect(a_request(:post, "#{base}/api/phoenix/group").with(body: { "name" => "Quarto", "applianceIds" => [ "AAA_SonarCloudService_luz_quarto" ] }.to_json)).to have_been_made.once
      expect(a_request(:put, %r{ApplianceGroup\.SALA})).to have_been_made.once
      expect(a_request(:put, %r{ApplianceGroup\.ESCRITORIO})).not_to have_been_made # grupo manual intocado
      expect(delete_any).not_to have_been_requested
      settings = integration.reload.settings
      expect(settings["groups"]).to eq(sala.id => { "id" => gid("SALA"), "name" => "Sala", "created_by_ma" => false },
                                       quarto.id => { "id" => gid("QUARTO"), "name" => "Quarto", "created_by_ma" => true })
      expect(settings["groups_sync"]).to include("ok" => true, "source" => "manual")
      expect(integration.status).to eq("ok")
      audit = AuditEvent.find_by!(action: "alexa.groups_sync")
      expect(audit.details).to include("created" => 1, "site_id" => site.id)
      expect(audit.details.to_json).not_to include("S1")
    end

    it "quem trocou de área sai do grupo antigo e entra no novo; membro manual fica" do
      integration.update!(settings: integration.settings.merge("groups" => {
                                                                  sala.id => { "id" => gid("SALA"), "name" => "Sala", "created_by_ma" => false },
                                                                  quarto.id => { "id" => gid("QUARTO"), "name" => "Quarto", "created_by_ma" => true } }))
      stub_reads(groups: [ { "groupId" => gid("SALA"), "name" => "Sala", "applianceIds" => %w[AAA_SonarCloudService_tomada AAA_SonarCloudService_luz_sala AlexaBridge_G0C@A3EH_G0C AAA_SonarCloudService_luz_quarto] },
                           { "groupId" => gid("QUARTO"), "name" => "Quarto", "applianceIds" => %w[MANUAL-1] } ])
      plan = sync.plan
      expect(plan.updates.find { |u| u[:group]["groupId"] == gid("SALA") }[:remove]).to eq([ "AAA_SonarCloudService_luz_quarto" ])
      expect(plan.updates.find { |u| u[:group]["groupId"] == gid("QUARTO") }[:after]).to eq(%w[MANUAL-1 AAA_SonarCloudService_luz_quarto])
      sync.apply!
      expect(a_request(:put, %r{ApplianceGroup\.SALA}).with(body: hash_including("applianceIds" => %w[AAA_SonarCloudService_tomada AAA_SonarCloudService_luz_sala AlexaBridge_G0C@A3EH_G0C]))).to have_been_made
    end

    it "grupo do MA vazio é apagado; grupo reusado vazio só se solta; membro manual segura o grupo do MA" do
      gone = create(:area, site: site, name: "Varanda")
      reused_gone = create(:area, site: site, name: "Jardim")
      manual_gone = create(:area, site: site, name: "Hall")
      integration.update!(settings: integration.settings.merge("groups" => {
                                                                  gone.id => { "id" => gid("VARANDA"), "name" => "Varanda", "created_by_ma" => true },
                                                                  reused_gone.id => { "id" => gid("JARDIM"), "name" => "Jardim", "created_by_ma" => false },
                                                                  manual_gone.id => { "id" => gid("HALL"), "name" => "Hall", "created_by_ma" => true } }))
      [ gone, reused_gone, manual_gone ].each(&:destroy!)
      stub_reads(groups: groups_json["applianceGroups"] + [
        { "groupId" => gid("VARANDA"), "name" => "Varanda", "applianceIds" => [] },
        { "groupId" => gid("JARDIM"), "name" => "Jardim", "applianceIds" => [] },
        { "groupId" => gid("HALL"), "name" => "Hall", "applianceIds" => %w[MANUAL-9 AlexaBridge_G0C@A3EH_G0C] }
      ])
      plan = sync.plan
      expect(plan.deletes.map { |d| d[:group]["name"] }).to eq([ "Varanda" ])
      expect(plan.unlinks.map { |d| d[:group]["name"] }).to eq([ "Jardim" ])
      sync.apply!
      expect(a_request(:delete, %r{ApplianceGroup\.VARANDA})).to have_been_made.once
      expect(a_request(:delete, %r{ApplianceGroup\.(JARDIM|HALL|SALA|ESCRITORIO)})).not_to have_been_made
      expect(a_request(:put, %r{ApplianceGroup\.HALL}).with(body: hash_including("applianceIds" => %w[MANUAL-9]))).to have_been_made
      links = integration.reload.settings["groups"]
      expect(links.values.map { |l| l["id"] }).not_to include(gid("VARANDA"), gid("JARDIM"), gid("HALL"))
    end

    it "renomear a área renomeia o grupo vinculado; com outro grupo de mesmo nome, não renomeia e mostra o conflito" do
      integration.update!(settings: integration.settings.merge("groups" => { quarto.id => { "id" => gid("QUARTO"), "name" => "Quarto velho", "created_by_ma" => true } }))
      stub_reads(groups: groups_json["applianceGroups"] + [ { "groupId" => gid("QUARTO"), "name" => "Quarto velho", "applianceIds" => %w[AAA_SonarCloudService_luz_quarto] } ])
      expect(sync.plan.renames.map { |u| [ u[:group]["name"], u[:rename] ] }).to eq([ [ "Quarto velho", "Quarto" ] ])
      expect(sync.plan.creates).to be_empty

      stub_reads(groups: groups_json["applianceGroups"] + [ { "groupId" => gid("QUARTO"), "name" => "Quarto velho", "applianceIds" => %w[AAA_SonarCloudService_luz_quarto] },
                                                            { "groupId" => gid("OUTRO"), "name" => "quarto", "applianceIds" => [] } ])
      plan = sync.plan
      expect(plan.renames).to be_empty
      expect(plan.conflicts).to eq([ { area: "Quarto", group: "Quarto velho" } ])
    end

    it "prévia velha não aplica (digest)" do
      stub_reads
      expect { sync.apply!(expected: "outro") }.to raise_error(described_class::Stale)
      expect(post_quarto).not_to have_been_requested
    end

    it "recusa passageira (429) não marca a integração com erro; sessão recusada marca" do
      stub_reads
      stub_request(:post, "#{base}/api/phoenix/group").to_return(status: 429)
      expect { sync.apply! }.to raise_error(Alexa::Client::Busy)
      expect(integration.reload.status).to eq("ok")
      expect(integration.settings["groups_sync"]).to include("ok" => false)

      stub_request(:post, "#{base}/api/phoenix/group").to_return(status: 401)
      expect { sync.apply! }.to raise_error(Alexa::Client::Error)
      expect(integration.reload).to have_attributes(status: "error")
      expect(integration.auth_error?).to be(true)
    end
  end

  describe "automática" do
    it "desligada por padrão: mudança de área não enfileira nada" do
      integration
      expect { quarto.update!(name: "Suíte") }.not_to have_enqueued_job(AlexaGroupsSyncJob)
    end

    it "ligada: área, área do ponto e exposição enfileiram uma vez por local (debounce)" do
      integration.merge_settings!("groups_auto" => true)
      expect do
        quarto.update!(name: "Suíte")
        luz_sala.update!(area: quarto)
        BridgeExposure.where(point: varanda).destroy_all
      end.to have_enqueued_job(AlexaGroupsSyncJob).with(integration.id).exactly(:once)
    end

    it "o job não roda com a ponte Matter desligada nem com erro de credencial" do
      integration.merge_settings!("groups_auto" => true)
      tenant.update!(settings: {})
      AlexaGroupsSyncJob.perform_now(integration.id)
      tenant.update!(settings: { "matter_bridge" => { "enabled" => true } })
      integration.error!(Integrations.auth(Alexa::Client::Error.new("sessão")))
      AlexaGroupsSyncJob.perform_now(integration.id)
      expect(a_request(:any, /alexa/)).not_to have_been_made
    end

    it "o job aplica com tudo ligado; Busy volta para a fila" do
      integration.merge_settings!("groups_auto" => true)
      stub_reads
      stub_request(:post, "#{base}/api/phoenix/group").to_return(status: 429, headers: { "Retry-After" => "30" })
      expect { AlexaGroupsSyncJob.perform_now(integration.id) }.to have_enqueued_job(AlexaGroupsSyncJob)
      stub_request(:post, "#{base}/api/phoenix/group").to_return(body: { "groupId" => gid("QUARTO") }.to_json)
      stub_request(:put, %r{#{base}/api/phoenix/group/}).to_return(body: "")
      AlexaGroupsSyncJob.perform_now(integration.id)
      expect(integration.reload.settings["groups_sync"]).to include("ok" => true, "source" => "auto")
    end
  end
end
