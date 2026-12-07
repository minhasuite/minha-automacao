require "rails_helper"
require "open3"

# Cofre de segredos (issues#146): situação pela idade e pelo prazo, a verificação "Segredos" da Saúde, o saneador
# e o bin/ma-env (mascarado).
RSpec.describe Secrets do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:now) { Time.zone.parse("2026-12-06 12:00") }

  around { |ex| travel_to(now) { ex.run } }

  describe ".status_for" do
    def status(**) = described_class.status_for(tenant, now: now, **)

    it "segue o prazo (365 dias, vencendo a 30), vazio, sem data, não usado, de fábrica e sem prazo" do
      expect(status(present: true, age_from: now - 10.days)).to eq("ok")
      expect(status(present: true, age_from: now - 340.days)).to eq("expiring")
      expect(status(present: true, age_from: now - 366.days)).to eq("expired")
      expect(status(present: false, age_from: now)).to eq("empty")
      expect(status(present: true, age_from: nil)).to eq("undated")
      expect(status(present: false, age_from: nil, used: false)).to eq("unused")
      expect(status(present: true, age_from: now, factory: true)).to eq("factory")
      expect(status(present: true, age_from: nil, no_expiry: true)).to eq("ok")

      described_class.save_max_age!(tenant, 90)
      expect(status(present: true, age_from: now - 100.days)).to eq("expired")
      expect { described_class.save_max_age!(tenant, 10) }.to raise_error(ArgumentError)
    end

    it "senha de fábrica pela lista declarada e final só com 12+ caracteres" do
      expect(described_class.factory?("Admin", "12345")).to be(true)
      expect(described_class.factory?("admin", "outra-senha")).to be(false)
      expect(described_class.tail("abcdefghijkl")).to eq("ijkl")
      expect(described_class.tail("curto")).to be_nil
    end

    it "o saneador troca o valor (inclusive codificado na URL) por [filtrado]" do
      msg = described_class.sanitize("falhou com a/b c&d em rtsp://admin:a%2Fb%20c%26d@x", "a/b c&d")
      expect(msg).to eq("falhou com [filtrado] em rtsp://admin:[filtrado]@x")
    end
  end

  describe "servidor (.env)" do
    it "usa a lista declarada: obrigatória ausente = vazio, opcional ausente = não usado, sem marcação = sem data" do
      env = { "DB_PASSWORD" => "x" * 24, "CF_TUNNEL_TOKEN" => "" }
      described_class.patch!(tenant, "server" => { "MQTT_PASSWORD" => "2026-11-01" })
      rows = Secrets::Sources::ServerEnv.entries(tenant, now, env: env.merge("MQTT_PASSWORD" => "y" * 24)).index_by(&:name)
      expect(rows["DB_PASSWORD"].status).to eq("undated")
      expect(rows["MQTT_PASSWORD"].status).to eq("ok")
      expect(rows["SUPERVISOR_TOKEN"].status).to eq("empty")
      expect(rows["CF_TUNNEL_TOKEN"].status).to eq("unused")
      expect(rows["SECRET_KEY_BASE"].no_expiry).to be(true)
      expect(rows.keys).to include("BLE_SCANNER_KEY", "DHCP_WATCH_KEY", "DATABASE_URL", "MQTT_URL", "FCM_CREDENTIALS_JSON")
      expect(rows.keys).not_to include("APP_HOST")
    end
  end

  describe Secrets::Sources::AiAccounts do
    it "provedor sem chave obrigatória e sem chave fica sem troca guiada; com chave ou chave obrigatória, com troca" do
      within(tenant) do
        AiAccount.create!(provider: "wyoming")
        AiAccount.create!(provider: "anthropic", api_key: "sk-ant-" + "x" * 20)
        rows = described_class.entries(tenant, now).index_by(&:key)
        expect(rows["ai-wyoming"]).to have_attributes(guided: false, action: nil)
        expect(rows["ai-anthropic"].guided).to be(true)
        expect(rows["ai-anthropic"].action[:url]).to end_with("/ai-anthropic/trocar")
        expect(Secrets::Rotation.target("ai-wyoming")).to be_nil
        expect(Secrets::Rotation.target("ai-anthropic")).to be_present
      end
    end
  end

  describe Secrets::Sources::HttpActions do
    it "a mesma cifra na definição e no rascunho conta uma vez; cifras diferentes contam cada uma" do
      node = ->(enc) { { "type" => "http", "secret" => { "enc" => enc } } }
      definition = { "actions" => [ node.("cifra-a"), { "then" => [ node.("cifra-b") ] } ] }
      draft = { "actions" => [ node.("cifra-a"), node.("cifra-b"), node.("cifra-c") ] }
      found = [ definition, draft ].flat_map { described_class.secrets_in(_1) }
      expect(found.uniq.size).to eq(3)
      expect(described_class.secrets_in({ "type" => "http", "secret" => "" })).to eq([])
    end
  end

  describe Secrets::Sources::Devices do
    it "pré-carrega os pontos: a troca guiada do go2rtc não consulta pontos por aparelho" do
      within(tenant) do
        2.times do |i|
          d = create(:device, site: site, name: "DVR #{i}", driver: "go2rtc", manufacturer: "Hikvision",
                              address: { "host" => "10.0.0.#{i + 1}", "username" => "admin" }, credential: "senha-#{'x' * 12}")
          create(:point, device: d, site: site, name: "Portão #{i}", capability: "stream", address: { "path" => "/Streaming/Channels/102" })
        end
      end
      sqls = []
      cb = ->(*, payload) { sqls << payload[:sql] if payload[:sql].include?(%("points")) }
      rows = ActiveSupport::Notifications.subscribed(cb, "sql.active_record") { within(tenant) { described_class.entries(tenant, now) } }
      expect(rows.map(&:guided)).to eq([ true, true ])
      expect(sqls.size).to eq(1)
    end
  end

  describe Health::Checks::Secrets do
    it "vencido, vazio e sem data = aviso (os do servidor juntos, com a contagem); fábrica = erro; sem valor nem nome no resumo" do
      stub_const("ENV", ENV.to_h.merge("DB_PASSWORD" => "x" * 24, "MQTT_PASSWORD" => "y" * 24))
      old = within(tenant) { create(:device, site: site, name: "Tomada", driver: "tuya_local", credential: "k" * 16) }
      old.update_columns(created_at: now - 400.days)
      within(tenant) { create(:device, site: site, name: "DVR", driver: "go2rtc", address: { "host" => "10.0.0.9", "username" => "admin" }, credential: "admin") }

      result = Health.run(tenant, only: "secrets").first
      by_status = result.items.group_by(&:status)
      expect(by_status["error"].map(&:title)).to eq([ "Senha da câmera/DVR (DVR · Casa)" ])
      expect(by_status["warn"].map(&:title)).to include("Chave local (Tuya) (Tomada · Casa)")
      undated = result.items.select { _1.key == "server:undated" }
      expect(undated.size).to eq(1)
      expect(undated.first.title).to match(/Servidor: \d+ segredo\(s\) sem data de troca/)
      expect(result.items.to_s).not_to include("k" * 16, "x" * 24)
      expect(result.items.find { _1.status == "error" }.fix[:url]).to include("/dispositivos/") # DVR sem canal: sem leitura de teste, vai à página do aparelho
    end
  end

  describe "bin/ma-env" do
    let(:script) { Rails.root.join("bin/ma-env").to_s }

    it "mostra nome, se está definida e o tamanho; valor só dos públicos; URL com a senha em ***" do
      Dir.mktmpdir do |dir|
        env = File.join(dir, ".env")
        File.write(env, <<~ENV)
          # comentário
          APP_HOST=192.168.0.10
          DB_PASSWORD=SenhaDoBancoSecreta123
          DATABASE_URL=postgresql://minha_automacao:SenhaDoBancoSecreta123@db:5432/minha_automacao
          export MQTT_PASSWORD="SenhaMqtt-999"
          MQTT_URL=mqtt://ma:Arroba@NoMeio77@mqtt:1883
          QUALQUER_OUTRA='valor-escondido'
          CF_TUNNEL_TOKEN=
        ENV
        out, status = Open3.capture2e("sh", script, env)
        expect(status).to be_success
        expect(out).not_to include("SenhaDoBancoSecreta123", "SenhaMqtt-999", "valor-escondido", "Arroba", "NoMeio77")
        expect(out).to include("mqtt://ma:***@mqtt:1883")
        expect(out).to include("APP_HOST                             192.168.0.10")
        expect(out).to match(/DB_PASSWORD\s+definida \(22 caracteres\)/)
        expect(out).to include("postgresql://minha_automacao:***@db:5432/minha_automacao")
        expect(out).to match(/MQTT_PASSWORD\s+definida \(13 caracteres\)/)
        expect(out).to match(/QUALQUER_OUTRA\s+definida \(15 caracteres\)/)
        expect(out).to match(/CF_TUNNEL_TOKEN\s+vazia/)
        expect(out).to match(/SUPERVISOR_TOKEN\s+FALTANDO \(obrigatória\)/)

        # DATABASE_URL é montada pelo compose a partir da DB_PASSWORD: fora do .env não é falta.
        File.write(env, "DB_PASSWORD=SenhaDoBancoSecreta123\n")
        out, = Open3.capture2e("sh", script, env)
        expect(out).not_to match(/DATABASE_URL\s+FALTANDO/)

        out, = Open3.capture2e({ "MA_ENV_LIST" => File.join(dir, "nao-existe") }, "sh", script, env)
        expect(out).not_to include("192.168.0.10", "SenhaDoBancoSecreta123") # sem a lista, tudo mascarado
      end
    end
  end
end
