# frozen_string_literal: true

# Relaunch needs its own frozen 20% holdout next to the auto-marketing one (gp#5125, plan section 4:
# stratified by prior-GMV band x dormancy band). The old unique index on user_id allowed one row per
# seller in total, so the program becomes part of the key.
class AddProgramAndStrataToMarketingHoldoutAssignments < ActiveRecord::Migration[8.1]
  OLD_INDEX = "index_marketing_holdout_assignments_on_user_id"
  NEW_INDEX = "index_marketing_holdout_assignments_on_user_id_and_program"

  def up
    # The default backfills every existing row as an auto-marketing assignment, which is what those
    # rows are: the table only ever held that program before this. The composite index goes on before
    # the old one comes off, so the table is never without a uniqueness guarantee - an assignment is
    # frozen at trigger, and a second row for one seller and program would move them between
    # treatment and holdout mid-read.
    change_table :marketing_holdout_assignments, bulk: true do |t|
      t.string :program, null: false, default: "auto_marketing"
      t.string :gmv_band
      t.string :dormancy_band
      t.index [:user_id, :program], unique: true, name: NEW_INDEX
      t.remove_index name: OLD_INDEX
    end
  end

  def down
    change_table :marketing_holdout_assignments, bulk: true do |t|
      t.index :user_id, unique: true, name: OLD_INDEX
      t.remove_index name: NEW_INDEX
      t.remove :dormancy_band
      t.remove :gmv_band
      t.remove :program
    end
  end
end
