# Portal de aulas (Portal::News): a moldura web lê o manifesto do site em toda página. Por padrão o site responde
# sem novidade; o spec do portal troca o corpo com stub_portal_manifest.
module PortalStub
  MANIFEST = %r{\Ahttps://www\.minhasuite\.com/[a-z]+/videos\.json\z}

  def stub_portal_manifest(novidades = [], status: 200)
    stub_request(:get, MANIFEST).to_return(status: status, body: { versao: 1, novidades: novidades }.to_json,
                                           headers: { "Content-Type" => "application/json" })
  end
end

RSpec.configure do |config|
  config.include PortalStub
  config.before { stub_portal_manifest }
end
