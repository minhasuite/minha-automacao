require "rails_helper"

# issues#116: LIGHT x SWITCH da descoberta da Alexa olha o nome, o nome falado,
# o ícone e, só sem nome falado, o nome do aparelho.
RSpec.describe Alexa::SmartHome::Interfaces::PowerController do
  def ponto(name:, alexa_name: nil, icon: nil, aparelho: nil)
    Point.new(name: name, alexa_name: alexa_name, icon: icon, capability: "onoff",
              device: aparelho && Device.new(name: aparelho))
  end

  def categoria(**) = within(create(:tenant)) { described_class.category_for(ponto(**)) }

  it "nome técnico com nome falado de luz vai como LIGHT" do
    expect(categoria(name: "Interruptor 1", alexa_name: "luz da cozinha", aparelho: "Interruptor 3 canais")).to eq("LIGHT")
  end

  it "sem nome falado, o nome do aparelho com luz classifica como LIGHT" do
    expect(categoria(name: "Interruptor 2", aparelho: "Luzes cozinha 3 canais")).to eq("LIGHT")
  end

  it "nome falado que não é luz vence o nome do aparelho" do
    expect(categoria(name: "Interruptor 2", alexa_name: "ventilador", aparelho: "Luzes cozinha 3 canais")).to eq("SWITCH")
  end

  it "sem luz no nome, no nome falado e no aparelho, e sem lâmpada, continua SWITCH" do
    expect(categoria(name: "Interruptor 1", alexa_name: "ventilador", icon: "fan", aparelho: "Interruptor 3 canais")).to eq("SWITCH")
  end

  it "ponto sem aparelho não quebra" do
    expect(categoria(name: "Interruptor 1")).to eq("SWITCH")
    expect(categoria(name: "Abajur")).to eq("LIGHT")
  end

  it "nome de luz e ícone de lâmpada continuam LIGHT" do
    expect(categoria(name: "Monitor 2")).to eq("LIGHT")
    expect(categoria(name: "Interruptor 1", alexa_name: "ventilador", icon: "light-bulb")).to eq("LIGHT")
  end
end
