# This migration comes from maglev_snapshots (originally 20261209000000)
class CreateMaglevSnapshots < ActiveRecord::Migration[7.2]
  def change
    create_table :maglev_snapshots do |t|
      t.string :name, null: false
      t.timestamps
    end
    add_index :maglev_snapshots, :name, unique: true
  end
end
