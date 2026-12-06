require "rails_helper"

# Revisão de segurança, parte 3 (docs/seguranca.md, item 3.10): SafeHttp, a saída HTTP para endereço
# digitado. Faixas internas em todas as grafias, DNS que devolve interno ou muda entre a checagem e
# a conexão, e redirect para dentro. Nada sai para a rede (WebMock e DNS falso).
RSpec.describe SafeHttp do
  let(:tenant) { create(:tenant) }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def blocked?(url) = (described_class.get(url) && false) rescue described_class::Blocked # rubocop:disable Style/RescueModifier

  it "bloqueia as faixas internas (IPv4, IPv6 e IPv4 dentro do IPv6)" do
    %w[
      http://127.0.0.1/ http://127.255.255.254/ http://10.0.0.1/ http://10.255.0.9/ http://172.16.0.1/ http://172.31.255.1/
      http://192.168.0.1/ http://192.168.68.199:8123/ http://169.254.169.254/latest/meta-data http://0.0.0.0/ http://0.1.2.3/
      http://100.64.0.1/ http://[::1]/ http://[::]/ http://[fc00::1]/ http://[fd12:3456::1]/ http://[fe80::1]/ http://[fec0::1]/
      http://[::ffff:127.0.0.1]/ http://[::ffff:10.0.0.1]/ http://[::ffff:7f00:1]/ http://[::127.0.0.1]/ http://[::ffff:0:a00:1]/
      http://[64:ff9b::a9fe:a9fe]/ http://[64:ff9b::7f00:1]/ http://[ff02::1]/
    ].each do |url|
      expect(blocked?(url)).to eq(described_class::Blocked), url
    end
    expect { described_class.get("http://172.32.0.1/") }.to raise_error(WebMock::NetConnectNotAllowedError) # fora de 172.16/12: passa (e o WebMock barra)
  end

  it "IP em decimal, octal ou hex não vira atalho: o DNS não acha e a conexão nunca vai pelo nome" do
    %w[2130706433 0177.0.0.1 0x7f.0.0.1 0x7f000001 017700000001 127.1 0].each do |host|
      allow(Resolv).to receive(:getaddresses).with(host).and_return([])
      expect { described_class.get("http://#{host}/") }.to raise_error(described_class::Error, /Não achei/), host
    end
    # Se algum DNS respondesse com o interno, cairia no bloqueio do mesmo jeito.
    allow(Resolv).to receive(:getaddresses).with("2130706433").and_return([ "127.0.0.1" ])
    expect { described_class.get("http://2130706433/") }.to raise_error(described_class::Blocked)
  end

  it "DNS que devolve interno (em qualquer posição) é bloqueado" do
    allow(Resolv).to receive(:getaddresses).with("misto.exemplo.com").and_return([ "93.184.216.34", "10.0.0.7" ])
    expect { described_class.get("https://misto.exemplo.com/") }.to raise_error(described_class::Blocked)
    allow(Resolv).to receive(:getaddresses).with("v6.exemplo.com").and_return([ "::ffff:192.168.1.1" ])
    expect { described_class.get("https://v6.exemplo.com/") }.to raise_error(described_class::Blocked)
    allow(Resolv).to receive(:getaddresses).with("localhost").and_call_original
    expect { described_class.get("http://localhost:5432/") }.to raise_error(described_class::Blocked)
  end

  it "DNS que muda entre a checagem e a conexão: a conexão fica presa ao IP checado" do
    answers = [ [ "93.184.216.34" ], [ "127.0.0.1" ] ]
    allow(Resolv).to receive(:getaddresses).with("troca.exemplo.com") { answers.shift || [ "127.0.0.1" ] }
    used = []
    allow_any_instance_of(Net::HTTP).to receive(:ipaddr=).and_wrap_original { |m, ip| used << ip; m.call(ip) } # rubocop:disable RSpec/AnyInstance
    stub_request(:get, "https://troca.exemplo.com/").to_return(body: "ok")
    expect(described_class.get("https://troca.exemplo.com/").body).to eq("ok")
    expect(used).to eq([ "93.184.216.34" ])
    expect(Resolv).to have_received(:getaddresses).once # uma resolução só: o Net::HTTP não resolve de novo
  end

  it "redirect para endereço interno (absoluto, IPv6 ou por nome) é bloqueado em cada salto" do
    allow(Resolv).to receive(:getaddresses).with("interno.exemplo.com").and_return([ "172.17.0.1" ])
    [ "http://127.0.0.1:3000/admin", "http://[::1]/", "http://interno.exemplo.com/", "http://169.254.169.254/latest" ].each_with_index do |to, i|
      stub_request(:get, "https://pub.exemplo.com/r#{i}").to_return(status: 302, headers: { "Location" => to })
      expect { described_class.get("https://pub.exemplo.com/r#{i}") }.to raise_error(described_class::Blocked), to
    end
    stub_request(:get, "https://pub.exemplo.com/salto").to_return(status: 301, headers: { "Location" => "https://pub2.exemplo.com/x" })
    stub_request(:get, "https://pub2.exemplo.com/x").to_return(status: 307, headers: { "Location" => "http://10.1.2.3/" })
    expect { described_class.get("https://pub.exemplo.com/salto") }.to raise_error(described_class::Blocked)
  end

  it "redirect para outro host não leva Authorization, Cookie nem chave" do
    stub_request(:get, "https://api.exemplo.com/a").to_return(status: 302, headers: { "Location" => "https://cdn.exemplo.net/b" })
    stub_request(:get, "https://cdn.exemplo.net/b").to_return(body: "ok")
    described_class.get("https://api.exemplo.com/a", headers: { "Authorization" => "Bearer segredo", "Cookie" => "s=1", "X-Api-Key" => "k", "Accept" => "*/*" })
    expect(a_request(:get, "https://cdn.exemplo.net/b").with { |r| r.headers.keys.map(&:downcase).none? { |k| k.in?(%w[authorization cookie x-api-key]) } }).to have_been_made
    expect(a_request(:get, "https://cdn.exemplo.net/b").with(headers: { "Accept" => "*/*" })).to have_been_made

    stub_request(:get, "https://api.exemplo.com/c").to_return(status: 302, headers: { "Location" => "/d" })
    stub_request(:get, "https://api.exemplo.com/d").to_return(body: "ok")
    described_class.get("https://api.exemplo.com/c", headers: { "Authorization" => "Bearer segredo" })
    expect(a_request(:get, "https://api.exemplo.com/d").with(headers: { "Authorization" => "Bearer segredo" })).to have_been_made # mesmo host: leva

    stub_request(:get, "https://api.exemplo.com:8443/e").to_return(status: 302, headers: { "Location" => "http://api.exemplo.com:8443/f" })
    stub_request(:get, "http://api.exemplo.com:8443/f").to_return(body: "ok")
    described_class.get("https://api.exemplo.com:8443/e", headers: { "Authorization" => "Bearer segredo" })
    expect(a_request(:get, "http://api.exemplo.com:8443/f").with { |r| r.headers.keys.map(&:downcase).exclude?("authorization") }).to have_been_made # https → http: não leva
  end

  it "a liberação do dono vale só para o que ele liberou" do
    tenant.update!(http_allow_text: "192.168.68.0/24")
    stub_request(:get, "http://192.168.68.10/").to_return(body: "ok")
    expect(described_class.get("http://192.168.68.10/").body).to eq("ok")
    expect { described_class.get("http://192.168.69.10/") }.to raise_error(described_class::Blocked)
    expect { described_class.get("http://127.0.0.1/") }.to raise_error(described_class::Blocked)
    expect(described_class.blocked?("x", "192.168.68.10", [])).to be(true) # sem instalação, sem liberação
  end
end
