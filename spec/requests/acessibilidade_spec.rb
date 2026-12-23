require "rails_helper"

# Acessibilidade das telas do cliente final (issues#127): o equivalente automático da rodada com NVDA/Orca.
# Sem navegador (decisão da Aprovação): Nokogiri sobre o HTML que o leitor de tela recebe. Roteiro manual e
# achados em docs/acessibilidade.md.
RSpec.describe "Acessibilidade das telas do cliente" do
  let(:user) { create(:user) }
  let(:tenant) { user.tenant }
  let!(:site) { within(tenant) { create(:site, name: "Casa") } }
  let(:area) { within(tenant) { Area.create!(site: site, name: "Sala") } }
  let(:device) { within(tenant) { create(:device, site: site, name: "Quadro da sala", driver: "virtual", area: area) } }
  let!(:luz) { within(tenant) { create(:point, device: device, site: site, area: area, key: "sala.luz", name: "Luz da sala", capability: "onoff", data_type: "bool", writable: true, value: true) } }
  let!(:abajur) { within(tenant) { create(:point, device: device, site: site, area: area, key: "sala.abajur", name: "Abajur", capability: "onoff", data_type: "bool", writable: true, value: false) } }
  let!(:temp) { within(tenant) { create(:point, device: device, site: site, area: area, key: "sala.temp", name: "Temperatura", capability: "measure", data_type: "decimal", unit: "°C", value: 23.5) } }
  let!(:brilho) { within(tenant) { create(:point, device: device, site: site, area: area, key: "sala.brilho", name: "Brilho", capability: "dimmer", data_type: "integer", unit: "%", writable: true, value: 40) } }
  let!(:aviso) { within(tenant) { Notifier.notify!(kind: "aviso", title: "Porta aberta", push: false, data: { "point_id" => luz.id, "site_id" => site.id }) } }

  def doc = Nokogiri::HTML5(response.body)

  # O que o leitor de tela fala como nome do elemento (versão enxuta do cálculo de nome acessível do W3C).
  def accessible_name(node, page)
    return node["aria-label"].strip if node["aria-label"].present?
    if node["aria-labelledby"].present?
      text = node["aria-labelledby"].split.filter_map { |id| page.at_css("##{id}")&.text }.join(" ").squish
      return text if text.present?
    end
    if node["id"].present? && (label = page.at_css(%(label[for="#{node['id']}"])))
      return label.text.squish if label.text.squish.present?
    end
    if (wrap = node.ancestors("label").first) && wrap.text.squish.present?
      return wrap.text.squish
    end
    return node["value"].to_s if node.name == "input" && %w[submit button reset].include?(node["type"]) && node["value"].present?
    return node["alt"].to_s if node.name == "input" && node["type"] == "image"
    visible = node.xpath(".//text()").reject { |t| t.ancestors.any? { |a| a["aria-hidden"] == "true" || a.name.in?(%w[script style template]) } }.map(&:text).join(" ").squish
    visible = node.css("img[alt]").map { |i| i["alt"] }.join(" ").squish if visible.blank?
    visible.presence || node["title"].to_s.strip.presence
  end

  def hidden?(node)
    node["type"] == "hidden" || node.ancestors.any? { |a| a.name == "template" || a["hidden"] || a["aria-hidden"] == "true" } || node["hidden"]
  end

  def audit(path)
    get path
    follow_redirect! while response.redirect?
    expect(response).to have_http_status(:ok)
    File.write(Rails.root.join("tmp", "a11y-#{path.parameterize}.html").tap { FileUtils.mkdir_p(_1.dirname) }, response.body) if ENV["A11Y_DUMP"]
    page = doc
    problems = []
    page.css("button, a[href], input, select, textarea, [role=button], [role=switch], [role=checkbox], [role=tab], [role=slider]").each do |n|
      next if hidden?(n)
      problems << "sem nome: #{n.to_html[0, 160]}" if accessible_name(n, page).blank?
    end
    page.css("img").each { |i| problems << "img sem alt: #{i.to_html[0, 120]}" unless i.key?("alt") }
    page.css("svg").each do |s|
      next if s.ancestors("svg").any? || s["aria-hidden"] == "true" || s["role"] == "img" && (s["aria-label"].present? || s.at_css("title"))
      next if s.ancestors.any? { |a| a["aria-hidden"] == "true" }
      problems << "svg sem aria-hidden nem nome: #{s.to_html[0, 120]}"
    end
    h1s = page.css("h1").reject { |h| hidden?(h) }
    problems << "h1 por página: #{h1s.size} (#{h1s.map { |h| h.text.squish }.join(' | ')})" unless h1s.size == 1
    last = 0
    page.css("h1, h2, h3, h4, h5, h6").reject { |h| hidden?(h) }.each do |h|
      lvl = h.name[1].to_i
      problems << "pulou de h#{last} para h#{lvl}: #{h.text.squish[0, 60]}" if last.positive? && lvl > last + 1
      last = lvl
    end
    page.css("[tabindex]").each { |n| problems << "tabindex positivo: #{n.to_html[0, 120]}" if n["tabindex"].to_i.positive? }
    page.css("[data-action]").each do |n|
      next unless n["data-action"].split.any? { |a| a.start_with?("click->") || !a.include?("->") }
      next if n.name.in?(%w[a button input select textarea summary label details form option dialog])
      # Fundo de folha (aria-hidden; fecha também por Esc) e lista com as opções clicáveis (o teclado fica no campo).
      next if n["aria-hidden"] == "true" || n["role"].in?(%w[listbox menu tablist grid tree radiogroup])
      next if n["role"].present? && n["tabindex"].present?
      problems << "clicável não nativo sem role/tabindex: #{n.to_html[0, 160]}"
    end
    # Foco visível: só o <main> (alvo do "pular para o conteúdo", tabindex=-1) apaga o contorno.
    page.css("[class*='outline-none']").each { |n| problems << "outline-none fora do main: #{n.to_html[0, 120]}" unless n.name == "main" && n["tabindex"] == "-1" }
    # Chave com estado (aria-pressed/aria-checked) diz o nome, não a ação: senão o leitor fala "Desligar Luz, pressionado".
    page.css("[aria-pressed], [aria-checked]").each do |n|
      label = accessible_name(n, page).to_s
      problems << "chave com a ação no rótulo: #{n.to_html[0, 160]}" if label.match?(/\A(Ligar|Desligar)\b/)
    end
    # Campo com nome técnico (o name do form) no lugar do rótulo.
    page.css("input[aria-label], select[aria-label], textarea[aria-label]").each do |n|
      problems << "campo nomeado pelo name: #{n.to_html[0, 160]}" if n["aria-label"] == n["name"]
    end
    ids = page.css("[id]").map { |n| n["id"] }
    dup = ids.tally.select { |_, c| c > 1 }.keys
    problems << "id repetido: #{dup.join(', ')}" if dup.any?
    expect(problems).to eq([]), "#{path}:\n#{problems.join("\n")}"
    page
  end

  describe "sem sessão" do
    it "login: nomes, um h1 e região que anuncia o erro" do
      page = audit("/entrar")
      expect(page.at_css("html")["lang"]).to be_present
      post "/entrar", params: { email: user.email, password: "errada" }
      follow_redirect! while response.redirect?
      erro = Nokogiri::HTML5(response.body).css("[role=alert], [aria-live=assertive]").map { |n| n.text.squish }.join(" ")
      expect(erro).to be_present
    end
  end

  describe "com sessão" do
    before { post("/entrar", params: { email: user.email, password: "12345678" }) }

    def live_regions(page)
      live = page.at_css("#a11y-live[data-controller='a11y-live']")
      expect(live).to be_present
      expect(live.at_css("[role=status][aria-live=polite][aria-atomic=true]")).to be_present
      expect(live.at_css("[aria-live=assertive]")).to be_present
      expect(live["data-a11y-live-sending-value"]).to eq("Enviando: %{what}")
      expect(live["data-a11y-live-failed-value"]).to eq("Não deu certo: %{what}")
      expect(live["data-a11y-live-notices-other-value"]).to eq("Avisos: %{count} não lidos")
      # Confirmação de comando crítico: <dialog> nativo (Esc fecha e o foco volta a quem abriu).
      expect(page.at_css("dialog")).to be_present
    end

    it "painel (Início): chaves com nome e estado, regiões vivas e ponto de entrada" do
      page = audit("/")
      live_regions(page)
      expect(page.at_css("main#conteudo")).to be_present
      expect(page.at_css("a[href='#conteudo']")).to be_present
      expect(page.at_css("button[role=switch][aria-checked=true][aria-label='Luz da sala']")).to be_present
      expect(page.at_css("button[role=switch][aria-checked=false][aria-label='Abajur']")).to be_present
      # "Ligados agora": a chave da linha diz o nome; a ação fica no title (Desligar).
      expect(page.at_css("button.ss-switch[aria-pressed=true][aria-label='Luz da sala'][title='Desligar']")).to be_present
      # O estado do tile é texto dentro do link dos detalhes (lido junto com o nome).
      expect(page.css("a.ss-device-text").map { |a| a.text.squish }).to include("Luz da sala Ligado", "Abajur Desligado")
    end

    it "aparelho" do
      page = audit("/dispositivos/#{device.id}")
      live_regions(page)
      expect(page.css("button[role=switch]").map { |b| b["aria-label"] }).to contain_exactly("Luz da sala", "Abajur")
    end

    it "ponto: favorito com estado, campo do valor com rótulo e unidade" do
      page = audit("/pontos/#{luz.id}")
      expect(page.at_css(".ss-like[aria-pressed]")).to be_present
      page = audit("/pontos/#{brilho.id}")
      input = page.at_css("input[name=value][type=number]")
      expect(input["aria-label"]).to be_nil
      expect(page.at_css(%(label[for="#{input['id']}"])).text.squish).to eq("Novo valor de Brilho (%)")
    end

    it "aparelho sem sinal: o tile diz que está sem sinal" do
      within(tenant) { luz.update!(quality: "unavailable") }
      page = audit("/dispositivos/#{device.id}")
      expect(page.text.squish).to include("Sem sinal")
    end

    it "comando que falha com resposta 200 manda X-Command-Error (o a11y_live anuncia na região assertive)" do
      frame = { "Turbo-Frame" => "point_#{luz.id}" }
      post "/pontos/#{luz.id}/comando", params: { command: "off" }, headers: frame
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Command-Error"]).to be_nil

      within(tenant) { device.update!(disabled: true) }
      post "/pontos/#{luz.id}/comando", params: { command: "on" }, headers: frame
      expect(response).to have_http_status(:ok)
      expect(CGI.unescape(response.headers["X-Command-Error"])).to eq("Ponto desativado.")

      # Widget do painel: o 303 volta para o quadro, e o GET do quadro repassa o erro do flash (aparelho ativo,
      # senão o quadro some; o erro vem do driver).
      within(tenant) { device.update!(disabled: false) }
      allow(Points::Command).to receive(:call).and_raise(Points::Command::Error.new(:driver_failed, "O aparelho não respondeu."))
      d = within(tenant) { Dashboard.ensure_for(site).first }
      wid = "wh-#{luz.id}"
      post "/pontos/#{luz.id}/comando", params: { command: "toggle", dashboard_id: d.id, widget_id: wid }, headers: { "Turbo-Frame" => "w_#{wid}" }
      expect(response).to have_http_status(:see_other)
      follow_redirect!(headers: { "Turbo-Frame" => "w_#{wid}" })
      expect(response).to have_http_status(:ok)
      expect(CGI.unescape(response.headers["X-Command-Error"])).to eq("O aparelho não respondeu.")
      get "/paineis/#{d.id}/w/#{wid}"
      expect(response.headers["X-Command-Error"]).to be_nil
    end

    it "avisos: título da lista antes dos dias" do
      page = audit("/notificacoes")
      expect(page.css("h2").map { |h| h.text.squish }).to include("Lista de avisos")
      live_regions(page)
    end
  end
end
