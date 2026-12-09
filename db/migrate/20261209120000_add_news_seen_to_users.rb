# Novidades do portal (issues#166): o "visto" é da conta. news_seen_on = linha de base (nula = o dia em que a conta
# nasceu: conta nova não ganha o histórico); news_seen_ids = os slugs vistos depois dela. Só aditiva.
class AddNewsSeenToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :news_seen_on, :date
    add_column :users, :news_seen_ids, :string, array: true, default: [], null: false
  end
end
