require "rails_helper"
require "rake"

# Ambiente da revisão de segurança (docs/seguranca.md): cria o esperado, é idempotente e recusa produção.
RSpec.describe Seguranca::Ambiente do
  before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("seguranca:ambiente") }

  def run_task(name)
    Rake::Task[name].reenable
    Rake::Task[name].invoke
  end

  it "rake seguranca:ambiente cria pessoas, papéis por local, pontos por risco, uma chave por escopo e a Alexa" do
    expect { run_task("seguranca:ambiente") }.to output(/seg\.dono@teste\.com.*read\s+svc_.*Alexa/m).to_stdout
    tenant = Tenant.find_by!(name: described_class::TENANT)
    expect(tenant.users.pluck(:email, :role)).to contain_exactly(
      [ "seg.dono@teste.com", "owner" ], [ "seg.admin@teste.com", "admin" ], [ "seg.membro@teste.com", "member" ], [ "seg.convidado@teste.com", "member" ]
    )
    expect(tenant.users.all? { |u| u.authenticate("12345678") }).to be(true)

    ActsAsTenant.with_tenant(tenant) do
      casa = Site.find_by!(name: "Casa Seg")
      loja = Site.find_by!(name: "Loja Seg")
      membro = User.find_by!(email: "seg.membro@teste.com")
      convidado = User.find_by!(email: "seg.convidado@teste.com")
      expect(SiteMembership.find_by!(site: casa, user: membro).role).to eq("resident")
      expect(SiteMembership.find_by!(site: loja, user: membro).role).to eq("guest")
      expect(SiteMembership.find_by!(site: casa, user: convidado).role).to eq("guest")
      expect(SiteMembership.find_by!(site: loja, user: convidado).role).to eq("operator")
      expect(Point.where(site: casa).pluck(:risk)).to contain_exactly("normal", "sensitive", "critical")
      expect(Device.where(site: casa).pluck(:driver)).to eq([ "virtual" ])
    end

    dono = User.find_by!(email: "seg.dono@teste.com")
    keys = dono.service_api_keys.active
    expect(keys.map(&:scopes)).to contain_exactly([ "read" ], [ "command" ], [ "write" ])
    expect(keys.map(&:site_ids).uniq.size).to eq(1)
    expect(dono.api_tokens.active.alexa.count).to eq(1)
    expect(Onboarding.pending?(dono)).to be(false)
  end

  it "rodar de novo não duplica e troca as chaves (as antigas caem); zerar apaga tudo" do
    first = described_class.criar!(out: StringIO.new)
    second = described_class.criar!(out: StringIO.new)
    expect(User.where("email LIKE 'seg.%'").count).to eq(4)
    expect(ServiceApiKey.find_by_token(first[:chaves]["read"])).to be_nil
    expect(ServiceApiKey.find_by_token(second[:chaves]["read"])).to be_present
    expect(ApiToken.find_alexa(first[:alexa])).to be_nil
    expect(ApiToken.find_alexa(second[:alexa])).to be_present

    expect { run_task("seguranca:zerar") }.to output(/apagada/).to_stdout
    expect(Tenant.exists?(name: described_class::TENANT)).to be(false)
    expect(User.where("email LIKE 'seg.%'")).to be_empty
    expect(described_class.zerar!(out: StringIO.new)).to be(false)
  end

  it "recusa produção (ambiente e zerar) sem criar nada" do
    allow(Rails.env).to receive(:production?).and_return(true)
    expect { run_task("seguranca:ambiente") }.to raise_error(SystemExit).and output(/recusado em produção/).to_stderr
    expect { run_task("seguranca:zerar") }.to raise_error(SystemExit).and output(/recusado em produção/).to_stderr
    expect(Tenant.exists?(name: described_class::TENANT)).to be(false)
  end

  it "não sequestra um e-mail de outra instalação" do
    create(:user, email: "seg.admin@teste.com")
    expect { described_class.criar!(out: StringIO.new) }.to raise_error(/outra instalação/)
  end
end
