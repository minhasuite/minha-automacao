require "rails_helper"

# issues#389: os frames com esqueleto vêm do Ss::SkeletonComponent(frame:) da gem, com o ss-skeleton no frame e o
# esqueleto como filho direto (o ss-skeleton só varre quando acha `:scope > .ss-skel`). Log do aplicativo e linha do
# tempo da câmera carregam na hora (sem loading); o formulário do editor de painel é lazy (eager: sem o atributo).
RSpec.describe "Esqueleto que se revela com varredura (issues#389)" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa", timezone: "America/Sao_Paulo") } }

  def sign_in = post("/entrar", params: { email: user.email, password: "12345678" })
  def frame(id) = Nokogiri::HTML(response.body).at_css("turbo-frame##{id}")

  def expect_skeleton_frame(f, loading:)
    expect(f).to be_present
    expect(f["data-controller"].split).to include("ss-skeleton")
    expect(f["loading"]).to eq(loading)
    expect(f.at_css("> .ss-skel")).to be_present
    expect(f["data-ss-skeleton-retry-value"]).to be_present
  end

  before { sign_in }

  describe "log do aplicativo" do
    let(:base) { "http://supervisor:8099" }

    around do |ex|
      old = %w[SUPERVISOR_URL SUPERVISOR_TOKEN].to_h { |k| [ k, ENV.fetch(k, nil) ] }
      ENV["SUPERVISOR_URL"] = base
      ENV["SUPERVISOR_TOKEN"] = "x" * 40
      ex.run
    ensure
      old.each { |k, v| ENV[k] = v }
    end

    it "frame app-log com ss-skeleton e ss-reload de 5 s, carregando na hora" do
      app = { "key" => "uptime_kuma", "installed" => true, "state" => "running", "version" => "1.0.0", "options" => {} }
      stub_request(:get, "#{base}/apps/uptime_kuma").to_return(body: { data: app }.to_json)
      get "/configuracoes/aplicativos/uptime_kuma", params: { aba: "log" }
      f = frame("app-log")
      expect_skeleton_frame(f, loading: nil)
      expect(f["data-controller"]).to eq("ss-skeleton ss-reload")
      expect(f["data-ss-reload-every-value"]).to eq("5000")
      expect(f["src"]).to eq("/configuracoes/aplicativos/uptime_kuma/log")
      expect(f["class"]).to eq("ss-live")
      expect(f.at_css("> .ss-skel")["class"].split).to include("mt-3")
      # O app (AppScreen) segue lendo o frame como bloco que recarrega a cada 5 s, como antes.
      blocos = AppScreen::Transcoder.call(response.body, path: "/configuracoes/aplicativos/uptime_kuma?aba=log").to_json
      expect(blocos).to include('"t":"reload","every":5000')
    end
  end

  describe "linha do tempo da câmera" do
    let!(:dvr) do
      within(tenant) do
        create(:device, site: site, driver: "go2rtc", name: "DVR", address: { "host" => "192.168.68.115", "username" => "admin" }).tap { |d| d.update!(credential: "s3nha") }
      end
    end
    let!(:garagem) { within(tenant) { create(:point, device: dvr, name: "Garagem", capability: "stream", address: { "path" => "/cam/realmonitor?channel=1&subtype=1" }) } }

    around do |ex|
      old = ENV.fetch("GO2RTC_URL", nil)
      ENV["GO2RTC_URL"] = "http://go2rtc:1984"
      ex.run
    ensure
      ENV["GO2RTC_URL"] = old
    end

    it "frame camera-timeline com ss-skeleton, carregando na hora, e o formulário do dia mirando nele" do
      get "/cameras/#{garagem.id}"
      f = frame("camera-timeline")
      expect_skeleton_frame(f, loading: nil)
      expect(f["src"]).to start_with("/cameras/#{garagem.id}/linha-do-tempo")
      expect(f["class"]).to eq("block mt-4")
      expect(Nokogiri::HTML(response.body).at_css("form[data-turbo-frame='camera-timeline']")).to be_present
    end
  end

  describe "formulário do editor de painel" do
    let!(:dashboard) do
      defn = { "schema_version" => 1, "views" => [ { "id" => "v", "title" => "Início", "sections" => [
        { "id" => "s1", "title" => "Um", "widgets" => [ { "id" => "a", "type" => "heading", "title" => "A" }, { "id" => "b", "type" => "heading", "title" => "B" } ] }
      ] } ] }
      within(tenant) { site.dashboards.create!(name: "Teste", kind: "custom", definition: defn).tap { |d| d.publish!(defn) } }
    end

    it "frames lazy com ss-skeleton e a falha da gem; o da linha aberta carrega na hora" do
      get "/paineis/#{dashboard.id}/editar", params: { view: "v", w: "b" }
      expect_skeleton_frame(frame("dw-wf-a"), loading: "lazy")
      expect_skeleton_frame(frame("dw-add-s1"), loading: "lazy")
      expect_skeleton_frame(frame("dw-wf-b"), loading: nil)
      expect(frame("dw-wf-a")["data-controller"]).to eq("ss-skeleton")
      expect(response.body).not_to include("editor-frame")
    end
  end
end
