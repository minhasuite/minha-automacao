require "rails_helper"

# Avaliar alertas (issues#128): a opção "Pedir avaliação" da ação Avisar, os
# botões no push (avaliação primeiro, "Silenciar" só com vaga), não juntar, o
# conjunto "IA retornos" (criado, completado ou livre) e a parte do resumo.
RSpec.describe "Avaliar alertas: ação, push, conjunto e resumo" do
  let(:tenant) { create(:tenant) }
  let(:owner) { create(:user, tenant: tenant, role: "owner", name: "Dona") }
  let(:member) { create(:user, tenant: tenant, role: "member", name: "Morador") }
  let(:site) { within(tenant) { create(:site, name: "Local") } }

  around { |ex| ActsAsTenant.with_tenant(tenant) { ex.run } }

  def build(actions)
    a = Automation.create!(site: site, name: "Calçada #{SecureRandom.hex(3)}", mode: "single")
    a.publish!({ "triggers" => [ { "type" => "manual" } ], "actions" => actions })
    a.update!(enabled: true)
    a
  end

  def errors(node) = Automations::Dsl.errors({ "triggers" => [ { "type" => "manual" } ], "actions" => [ { "type" => "notify", "title" => "x" }.merge(node) ] }, site).join(" | ")

  def notice(data = {}, user: owner)
    Notification.create!(kind: "automacao", title: "Calçada", user: user, data: { "site_id" => site.id, "evaluate" => true }.merge(data))
  end

  describe "ação Avisar" do
    it "valida: avaliação com 2 botões próprios e id reservado ma-" do
      two = [ { "id" => "a", "title" => "A" }, { "id" => "b", "title" => "B" } ]
      expect(errors("evaluate" => true, "buttons" => two)).to include("no máximo 1 botão próprio")
      expect(errors("evaluate" => true, "buttons" => two.first(1))).to eq("")
      expect(errors("buttons" => [ { "id" => "ma-x", "title" => "X" } ])).to include("reservado do sistema")
    end

    it "manda o aviso com evaluate, sem juntar, e o trace e a simulação dizem 'pede avaliação'" do
      owner
      a = build([ { "type" => "notify", "channels" => [ "in_app" ], "title" => "Pessoa na calçada", "evaluate" => true, "merge" => "2m" } ])
      expect(a.simulate!.steps.last["detail"]).to include("pede avaliação")
      run = a.fire!({ "type" => "manual" })
      expect(run.steps.last["detail"]).to include("pede avaliação")
      n = Notification.sole
      expect(n.data).to include("evaluate" => true, "automation_id" => a.id)
      expect(n.data).not_to have_key("merge_key")
      expect(n.evaluation_actions.pluck("id")).to eq(%w[ma-ia-ok ma-ia-falso])
      expect(Notifications::Merge.mergeable?(n.data.merge("merge_key" => "k", "merge_s" => 60))).to be false
    end
  end

  describe "Push::Message" do
    it "avaliação primeiro, depois o próprio; sem vaga para o Silenciar" do
      n = notice({ "automation_id" => SecureRandom.uuid, "actions" => [ { "id" => "abrir", "title" => "Abrir" } ] })
      h = Push::Message.new(n, owner).to_h
      expect(h["actions"].pluck("action")).to eq(%w[ma-ia-ok ma-ia-falso abrir])
      expect(h["actions"].first["title"]).to eq("Correto")
      expect(h.dig("data", "token")).to be_present
    end

    it "sem avaliação, o Silenciar volta; depois de avaliado, os botões saem" do
      n = notice({ "automation_id" => SecureRandom.uuid, "evaluate" => false })
      expect(Push::Message.new(n, owner).to_h["actions"].pluck("action")).to eq([ Notification::MUTE_ACTION ])
      e = notice({ "automation_id" => SecureRandom.uuid })
      expect(Push::Message.new(e, owner).to_h["actions"].pluck("action")).not_to include(Notification::MUTE_ACTION)
      e.evaluate!("ma-ia-ok", owner)
      expect(Push::Message.new(e.reload, owner).to_h["actions"].pluck("action")).to eq([ Notification::MUTE_ACTION ])
    end

    it "títulos no idioma da pessoa" do
      owner.update!(dashboard_prefs: { "locale" => "en" })
      expect(Push::Message.new(notice, owner).to_h["actions"].pluck("title")).to eq([ "Correct", "False alarm" ])
    end
  end

  describe "conjunto IA retornos" do
    it "cria quando falta, com os campos tipados" do
      n = notice({ "automation_id" => build([ { "type" => "notify", "title" => "x" } ]).id })
      expect(n.evaluate!("ma-ia-ok", owner)).to be true
      ds = Dataset.find_by!(site: site, key: "ia_retornos")
      expect(ds.fields).to include({ "name" => "result", "type" => "text" }, { "name" => "alerted_at", "type" => "time" })
      expect(ds.records.sole.data).to include("result" => "correto", "automation" => a_string_starting_with("Calçada"), "user" => "Dona")
      expect(n.evaluate!("ma-ia-falso", owner)).to be false
    end

    it "tipado existente ganha os campos que faltam sem perder os dele" do
      ds = Dataset.create!(site: site, name: "IA retornos", key: "ia_retornos", fields: [ { "name" => "camera", "type" => "text" }, { "name" => "result", "type" => "text" } ])
      notice.evaluate!("ma-ia-falso", owner)
      ds.reload
      expect(ds.field_names.first(2)).to eq(%w[camera result])
      expect(ds.field_names).to include("notification_id", "answered_at")
      expect(ds.records.sole.data["result"]).to eq("falso_alarme")
    end

    it "livre aceita o registro como está" do
      ds = Dataset.create!(site: site, name: "IA retornos", key: "ia_retornos")
      notice.evaluate!("ma-ia-ok", owner)
      expect(ds.reload.fields).to eq([])
      expect(ds.records.sole.data).to include("result" => "correto", "title" => "Calçada")
    end

    it "corrida no primeiro uso do local: quem perde usa o conjunto da outra e grava a linha" do
      allow(Dataset).to receive(:create!).and_wrap_original do |original, **attrs|
        original.call(**attrs) # a outra avaliação cria primeiro
        raise ActiveRecord::RecordNotUnique, "index_datasets_on_site_id_and_key"
      end
      expect(Rails.error).not_to receive(:report)
      expect(notice.evaluate!("ma-ia-ok", owner)).to be true
      expect(Dataset.where(site: site, key: "ia_retornos").sole.records.sole.data["result"]).to eq("correto")
    end

    it "erro ao gravar não desfaz a avaliação" do
      Dataset.create!(site: site, name: "IA retornos", key: "ia_retornos", fields: [ { "name" => "result", "type" => "number" } ])
      expect(Rails.error).to receive(:report)
      n = notice
      expect(n.evaluate!("ma-ia-ok", owner)).to be true
      expect(n.reload.evaluation["result"]).to eq("ok")
    end
  end

  describe "resumo diário" do
    it "a parte aparece só com pendentes, respeita for_user e traz o link" do
      expect(Notifications::Digest.build(owner).pluck("key")).not_to include("feedback")
      notice(user: owner)
      notice(user: member)
      notice({ "evaluation" => { "result" => "ok" } }, user: owner)
      travel_to(2.days.ago) { notice(user: owner) }
      part = Notifications::Digest.build(owner).find { |p| p["key"] == "feedback" }
      expect(part).to include("label" => "Avalie os alertas de ontem", "lines" => [ "1 alerta sem avaliação" ], "url" => "/notificacoes?evaluation=pending")
      expect(Notifications::Digest.build(owner).find { |p| p["key"] == "notices" }).not_to have_key("url")
      member_part = Notifications::Digest.build(member).find { |p| p["key"] == "feedback" }
      expect(member_part["lines"]).to eq([ "1 alerta sem avaliação" ])
    end

    it "o texto do push do resumo inclui a linha nova" do
      notice(user: owner)
      Notifications::Digest.deliver(owner)
      expect(Notification.find_by(kind: "resumo_diario").body).to include("1 alerta sem avaliação")
    end
  end
end
