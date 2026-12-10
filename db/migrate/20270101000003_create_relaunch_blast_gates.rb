# frozen_string_literal: true

class CreateRelaunchBlastGates < ActiveRecord::Migration[8.1]
  def change
    create_table :relaunch_blast_gates do |t|
      t.references :post_email_blast, null: false, index: { unique: true }
      t.integer :audience_size, null: false
      t.string :state, null: false
      t.datetime :check_at, index: true
      t.timestamps
    end

    create_table :relaunch_blast_recipients do |t|
      t.bigint :relaunch_blast_gate_id, null: false
      t.bigint :audience_member_id, null: false
      t.integer :batch_number, null: false
      t.boolean :processed, null: false, default: false
      t.boolean :handoff_pending, null: false, default: false
      t.boolean :accepted, null: false, default: false
      t.boolean :delivered, null: false, default: false
      t.boolean :bounced, null: false, default: false
      t.boolean :failed, null: false, default: false
      t.boolean :complained, null: false, default: false
      t.index [:relaunch_blast_gate_id, :processed, :batch_number], name: :index_relaunch_pending_batches
      t.index [:relaunch_blast_gate_id, :audience_member_id], unique: true, name: :index_relaunch_wave_members
    end
  end
end
