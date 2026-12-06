# Canais beta e estável (issues#144): quando cada piloto passou a rodar cada beta e as falhas dela nesse período
# ({tag → {"since", "failures" => [{"reason", "at"}]}}), lido pelo `Integrator::Promotion`. Fica na própria
# instalação (cai com ela, entra no export e na limpeza da conta junto), com a poda de 90 dias no `Integrator::Watch.tick`.
# O grupo Piloto/Cliente é a onda que já existe (`installations.wave`, issues#141). Só aditiva.
class AddBetaRunsToInstallations < ActiveRecord::Migration[8.1]
  def change
    add_column :installations, :beta_runs, :jsonb, null: false, default: {}
  end
end
