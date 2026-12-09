require "rails_helper"

# db/seeds/demo.rb: a casa de demonstração da VPS e da gravação dos vídeos.
RSpec.describe "db/seeds/demo.rb" do
  let(:arquivo) { Rails.root.join("db/seeds/demo.rb") }

  def semear(*args)
    original = ARGV.dup
    ARGV.replace(args)
    expect { load arquivo }.to output(/demo:/).to_stdout
  ensure
    ARGV.replace(original)
  end

  def sem_parar(*args)
    original = ARGV.dup
    ARGV.replace(args)
    expect { load arquivo }.to raise_error(SystemExit).and output.to_stderr
  ensure
    ARGV.replace(original)
  end

  it "cria a casa no tenant do dono, sem criar usuário nem trocar a senha, e roda de novo sem duplicar" do
    dono = create(:user, email: "dono@exemplo.com", password: "senha-dele-1")
    digest = dono.password_digest

    expect { semear("dono@exemplo.com") }.not_to change(User, :count)
    semear("dono@exemplo.com")

    expect(dono.reload.password_digest).to eq(digest)
    ActsAsTenant.with_tenant(dono.tenant) do
      site = Site.find_by!(name: "Casa de demonstração")
      expect(Area.where(site: site).pluck(:name)).to match_array(%w[Sala Cozinha Quarto Varanda])
      # 10 aparelhos virtuais (o 11º é o aparelho dos helpers, onde mora a zona).
      expect(Device.where(site: site, driver: "virtual").where(external_id: nil).count).to eq(10)
      expect(Point.find_by!(site: site, key: "luz_da_sala.luz").value).to be(true)
      expect(site.points.where(helper: "zone").pluck(:name)).to eq([ "Trabalho" ])
      expect([ site.latitude.to_f, site.longitude.to_f ]).to eq([ -23.5614, -46.6559 ])
      expect(SiteMembership.find_by!(site: site, user: dono).role).to eq("owner")
    end
    expect(Onboarding.pending?(dono.reload)).to be(false)
    expect(Onboarding.state(dono.tenant)["finished_at"]).to be_present
    expect(ActsAsTenant.without_tenant { Site.exists?(name: "Casa de demonstração") }).to be(true)
  end

  it "não semeia sem e-mail, com e-mail desconhecido ou de quem não é dono" do
    create(:user, email: "morador@exemplo.com", role: "member")

    sem_parar
    sem_parar("ninguem@exemplo.com")
    sem_parar("morador@exemplo.com")
    expect(ActsAsTenant.without_tenant { Site.count }).to eq(0)
  end
end
