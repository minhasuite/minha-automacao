require "rails_helper"

# A nuvem de reserva do tuya_local (issues#416): sem IP ou com a conexão local que
# nem abriu (Transient::NotSent), o comando vai pela conta; depois que algo saiu
# pela rede, o erro sobe e a nuvem não é chamada (nunca repete o comando).
RSpec.describe Drivers::TuyaLocal do
  let(:tenant) { create(:tenant) }
  let(:site) { within(tenant) { create(:site) } }
  let(:integration) { within(tenant) { site.integrations.create!(driver: "tuya", name: "Smart Life", credentials: { "user_code" => "x" }.to_json) } }
  let(:cloud) { instance_double(Drivers::TuyaCloud, execute: :cloud) }

  around { |ex| within(tenant) { ex.run } }

  before { allow(Drivers::TuyaCloud).to receive(:new).and_return(cloud) }

  def point(host: "192.168.68.142", code: "switch_1", with_integration: true)
    d = create(:device, site: site, driver: "tuya_local", external_id: "dev1", credential: "k" * 16, integration: (integration if with_integration),
                        address: host ? { "host" => host, "version" => "3.5" } : {})
    create(:point, device: d, site: site, capability: "onoff", address: { "dps" => "1", "code" => code }.compact)
  end

  def conn_double(connect_error: nil, set_error: nil)
    conn = instance_double(Tuya::Connection, close: nil, status: { "1" => true })
    connect_error ? allow(conn).to(receive(:connect).and_raise(connect_error)) : allow(conn).to(receive(:connect).and_return(conn))
    set_error ? allow(conn).to(receive(:set).and_raise(set_error)) : allow(conn).to(receive(:set))
    allow(Tuya::Connection).to receive(:new).and_return(conn)
    conn
  end

  it "sem host: pela nuvem" do
    p = point(host: nil)
    described_class.new.execute(p, "on", nil)
    expect(cloud).to have_received(:execute).with(p, "on", nil)
  end

  it "conexão que nem abriu (ConnectError): pela nuvem" do
    p = point
    conn_double(connect_error: Tuya::Connection::ConnectError.new("sem conexão"))
    described_class.new.execute(p, "on", nil)
    expect(cloud).to have_received(:execute).with(p, "on", nil)
  end

  it "erro depois do envio: sobe sem chamar a nuvem" do
    p = point
    conn_double(set_error: Tuya::Connection::Error.new("conexão caiu"))
    expect { described_class.new.execute(p, "on", nil) }.to raise_error(Tuya::Connection::Error, /caiu/)
    expect(cloud).not_to have_received(:execute)
  end

  it "erro do write_dps na conexão do ouvinte que não é NotSent: sobe" do
    p = point
    live = instance_double(Tuya::Connection)
    allow(live).to receive(:write_dps).and_raise(Tuya::Connection::Error, "conexão caiu")
    allow(Tuya::Listener).to receive(:connection).and_return(live)
    expect { described_class.new.execute(p, "on", nil) }.to raise_error(Tuya::Connection::Error)
    expect(cloud).not_to have_received(:execute)
  end

  it "sem address.code (ou sem integração): sobe o erro local" do
    [ point(code: nil), point(with_integration: false) ].each do |p|
      conn_double(connect_error: Tuya::Connection::ConnectError.new("sem conexão"))
      expect { described_class.new.execute(p, "on", nil) }.to raise_error(Tuya::Connection::ConnectError)
    end
    expect(cloud).not_to have_received(:execute)
  end

  it "ponto crítico segue a mesma regra" do
    p = point
    p.update!(risk: "critical")
    conn_double(connect_error: Tuya::Connection::ConnectError.new("sem conexão"))
    described_class.new.execute(p, "on", nil)
    expect(cloud).to have_received(:execute)
  end
end
