require "rails_helper"
require Rails.root.join("supervisor/server").to_s

# issues#164: a release (beta e estável) sai no job build, antes do manifesto arm64 (imagem-arm64.yml). Um Raspberry
# Pi que tenta a versão nova antes do arm64 existir não pode contar isso como falha: sem failed_tag, sem aviso, e o
# Atualizar sozinho tenta de novo na próxima janela. Em amd64 nada muda.
RSpec.describe "Atualização: versão ainda sem imagem para o processador" do
  let(:owner) { create(:user, email: "teste.dono.arch@ex.com") }
  let(:tenant) { owner.tenant }
  let(:base) { "http://supervisor:8099" }
  let(:settings_file) { Rails.root.join("tmp/teste-arch-settings-#{SecureRandom.hex(4)}.json").to_s }
  let(:status_file) { Rails.root.join("tmp/teste-arch-status-#{SecureRandom.hex(4)}.json").to_s }
  let(:releases_url) { "https://api.github.com/repos/minhasuite/minha-automacao/releases" }
  let(:image) { "ghcr.io/minhasuite/minha-automacao:v1.1.0" }
  let(:at) { Time.zone.parse("2026-11-04 03:30") }

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def notifications = within(tenant) { Notification.where(kind: "sistema").count }

  around do |ex|
    with_env("SUPERVISOR_URL" => base, "SUPERVISOR_TOKEN" => "x" * 40, "IMAGE" => "ghcr.io/minhasuite/minha-automacao:latest-stable",
             "RELEASE_TAG" => "v1.0.0", "UPDATE_SETTINGS_FILE" => settings_file, "UPDATE_STATUS_FILE" => status_file) { ex.run }
  ensure
    FileUtils.rm_f([ settings_file, status_file ])
  end

  before do
    Rails.cache.clear
    within(tenant) { create(:site) }
    stub_request(:get, "#{releases_url}/latest")
      .to_return(status: 200, body: { tag_name: "v1.1.0", body: "estável", published_at: (at - 3.days).iso8601 }.to_json)
    Updates.configure!(channel: "stable", auto: "1", window_start: "3")
  end

  def sem_arm64
    stub_request(:post, "#{base}/system/update").with(body: { image: image }.to_json)
      .to_return(status: 422, body: { error: "Ainda não disponível para este processador (arm64).", code: "arch_unavailable", arch: "arm64" }.to_json)
  end

  it "o supervisor diz que não há imagem para o processador: sem failed_tag, sem aviso e tenta na próxima janela" do
    pedido = sem_arm64
    expect { expect(Updates::Auto.start_if_due!(at)).to eq(:unavailable) }.not_to(change { notifications })
    expect(Updates.settings["failed_tag"]).to be_nil
    expect(Updates.settings["unavailable_tag"]).to eq("v1.1.0")

    # Na mesma janela não insiste; na de amanhã tenta de novo (e o arm64 já saiu).
    expect(Updates::Auto.start_if_due!(at + 30.minutes)).to eq(:unavailable)
    expect(pedido).to have_been_requested.once
    stub_request(:post, "#{base}/system/update").with(body: { image: image }.to_json).to_return(status: 202, body: "{}")
    expect(Updates::Auto.start_if_due!(at + 1.day)).to eq(:started)
    expect(Updates.settings["auto_started"]).to eq("v1.1.0")
    expect { Updates::Auto.notify_result! }.not_to(change { notifications })
  end

  it "o bin/ma-update acha a imagem de outro processador: sem failed_tag e sem aviso; falha de pull comum continua marcando" do
    File.write(status_file, { state: "unavailable", step: "pull", to: image, at: (at - 10.minutes).utc.iso8601, message: "" }.to_json)
    travel_to(at) do
      expect { Updates::Auto.notify_result! }.not_to(change { notifications })
      expect(Updates.settings["failed_tag"]).to be_nil
      expect(Updates.settings["unavailable_tag"]).to eq("v1.1.0")
      expect(Updates::Auto.start_if_due!(at)).to eq(:unavailable)

      File.write(status_file, { state: "failed", step: "pull", to: image, at: at.utc.iso8601,
                                message: "Não deu para baixar a imagem nova; nada foi trocado." }.to_json)
      expect { Updates::Auto.notify_result! }.to change { notifications }.by(1)
      expect(Updates.settings["failed_tag"]).to eq("v1.1.0")
      expect(Updates::Auto.start_if_due!(at + 1.day)).to eq(:failed_before)
    end
  end

  it "na tela, o botão mostra que ainda não há versão para este processador e volta depois" do
    post "/entrar", params: { email: owner.email, password: "12345678" }
    sem_arm64
    post "/configuracoes/sistema/atualizar", params: { tag: "v1.1.0" }
    expect(flash[:alert]).to eq("Ainda não disponível para este processador.")
    expect(Updates.settings["failed_tag"]).to be_nil

    get "/configuracoes/sistema"
    doc = Nokogiri::HTML(response.body)
    botao = doc.at_xpath("//button[contains(., 'Ainda não disponível para este processador')]")
    expect(botao).to be_present
    expect(botao["disabled"]).to be_present
    expect(doc.at_css("#up-unavailable").text).to include("v1.1.0", "próxima janela")
    expect(response.body).not_to include("Atualizar agora")

    travel_to(Updates::ARCH_RETRY.from_now + 1.minute) do
      get "/configuracoes/sistema"
      expect(response.body).to include("Atualizar agora")
    end
  end

  it "o estado unavailable do bin/ma-update aparece na tela sem tom de erro" do
    post "/entrar", params: { email: owner.email, password: "12345678" }
    File.write(status_file, { state: "unavailable", step: "pull", to: image, at: Time.current.utc.iso8601, message: "" }.to_json)
    get "/configuracoes/sistema"
    expect(response.body).to include("A versão v1.1.0 ainda não está disponível para este processador; nada foi trocado.")
    expect(Nokogiri::HTML(response.body).at_css("p.text-muted[role=status]")).to be_present
  end

  describe "supervisor: POST /system/update" do
    before { allow(Supervisor).to receive(:log) }

    let(:docker) { FakeDocker.new }
    let(:app) { Supervisor::App.new(docker: docker, token: "t" * 40, network: "ma-apps", project: "minha-automacao") }

    def req(body)
      env = Rack::MockRequest.env_for("/system/update", method: "POST", input: body.to_json, "HTTP_AUTHORIZATION" => "Bearer #{'t' * 40}")
      status, _h, out = app.call(env)
      [ status, JSON.parse(out.join) ]
    end

    def arquiteturas(host:, imagem:)
      allow(docker).to receive(:call).and_wrap_original do |m, method, path, **kw|
        case [ method, path ]
        in [ :get, "/info" ] then [ 200, { "Architecture" => host } ]
        in [ :get, %r{\A/images/.+/json\z} ] then [ 200, { "Architecture" => imagem } ]
        else m.call(method, path, **kw)
        end
      end
    end

    before do
      docker.add(labels: { "com.docker.compose.project" => "minha-automacao", "com.docker.compose.service" => "supervisor",
                           "com.docker.compose.project.working_dir" => "/opt/minha-automacao" })
    end

    def atualizador? = docker.calls.any? { |c| c[1] == "/containers/create" }

    it "manifesto sem o arm64: 422 com o motivo, sem começar o bin/ma-update" do
      allow(docker).to receive(:pull).and_raise(Supervisor::Error, "no matching manifest for linux/arm64/v8 in the manifest list entries")
      allow(docker).to receive(:call).and_wrap_original do |m, method, path, **kw|
        case [ method, path ]
        in [ :get, "/info" ] then [ 200, { "Architecture" => "aarch64" } ]
        in [ :get, %r{\A/images/} ] then [ 404, {} ]
        else m.call(method, path, **kw)
        end
      end
      status, body = req(image: image)
      expect([ status, body["code"], body["arch"] ]).to eq([ 422, "arch_unavailable", "arm64" ])
      expect(atualizador?).to be(false)
    end

    it "imagem só amd64 num Pi: 422, apaga a imagem baixada e não começa; mesma arquitetura segue como antes" do
      arquiteturas(host: "aarch64", imagem: "amd64")
      status, body = req(image: image)
      expect([ status, body["code"] ]).to eq([ 422, "arch_unavailable" ])
      expect(docker.calls).to include([ :delete, "/images/#{image}", nil, {} ])
      expect(atualizador?).to be(false)

      arquiteturas(host: "x86_64", imagem: "amd64")
      expect(req(image: image).first).to eq(202)
      expect(atualizador?).to be(true)
    end

    it "outra falha de download continua sendo erro (sem o código de arquitetura)" do
      allow(docker).to receive(:pull).and_raise(Supervisor::Error, "denied")
      allow(docker).to receive(:call).and_wrap_original do |m, method, path, **kw|
        path.start_with?("/images/") ? [ 404, {} ] : m.call(method, path, **kw)
      end
      status, body = req(image: image)
      expect(status).to eq(422)
      expect(body["code"]).to be_nil
    end
  end

  it "o bin/ma-update grava unavailable para imagem de outro processador, sem trocar nada" do
    script = Rails.root.join("bin/ma-update").read
    trecho = script[/status running pull ""\n(.*?)\n# O compose da versão nova/m, 1]
    expect(trecho).to include("status unavailable pull", "uname -m", "{{.Architecture}}", "no matching manifest")
    expect(trecho).not_to include("up ")
  end
end
