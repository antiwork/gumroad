# frozen_string_literal: true

# One row per lifecycle mail we send to a seller (gp#5666).
#
# seller_lifecycle_daily.last_installment_sent_at tracks the seller's own posts to their audience,
# not mail from us, so the plan's cap on lifecycle mail ("one per 30 days, three per dormancy
# cycle", gp#5125 section 4) has nowhere to read from until we record our own sends.
class CreateLifecycleEmailDeliveries < ActiveRecord::Migration[7.1]
  # Renumbered from 20261231000003 to keep this version above the highest one main had when the
  # branch merged, and staging had already applied it under the old version. The renumbered version
  # reads as pending against that database, so without the guard db:migrate re-runs create_table on a
  # table that is already there and aborts every later migration in the same run.
  def change
    create_table :lifecycle_email_deliveries, if_not_exists: true do |t|
      t.bigint :user_id, null: false
      t.string :kind, limit: 32, null: false
      # The day we sent it: the unique index below is the last line of defence against two runs
      # mailing the same seller on the same day.
      t.date :sent_on, null: false
      # The sale that started this dormancy: a new sale opens a new cycle, so the cap of three is
      # read against the cycle the seller is in rather than against all time.
      t.datetime :cycle_anchor_at
      t.timestamps

      # Two runs of the monthly pass can reach the same seller at once; this index is what makes
      # the second one a no-op rather than a second mail.
      t.index [:user_id, :kind, :sent_on], unique: true, name: "index_lifecycle_email_deliveries_on_user_kind_day"
      t.index [:user_id, :kind, :created_at], name: "index_lifecycle_email_deliveries_on_user_kind_created"
    end
  end
end
