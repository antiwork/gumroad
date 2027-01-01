# frozen_string_literal: true

class AddReturnedCostCentsToLuluPrintJobs < ActiveRecord::Migration[8.1]
  def change
    add_column :lulu_print_jobs, :returned_cost_cents, :integer, null: false, default: 0
  end
end
