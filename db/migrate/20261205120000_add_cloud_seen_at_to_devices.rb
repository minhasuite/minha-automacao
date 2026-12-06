# Contato pela nuvem separado do local (issues#114): a nuvem Tuya grava só
# cloud_seen_at no aparelho com IP; last_seen_at e status ficam para a rede local.
class AddCloudSeenAtToDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :devices, :cloud_seen_at, :datetime
  end
end
