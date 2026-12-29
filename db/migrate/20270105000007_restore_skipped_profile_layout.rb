# frozen_string_literal: true

class RestoreSkippedProfileLayout < ActiveRecord::Migration[8.1]
  # Some previews recorded 20270105000003 for affiliate requests or memberships.
  # Rails then skipped AddProfileLayoutToSellerProfiles on those databases.
  def up
    add_column :seller_profiles, :profile_layout, :string, if_not_exists: true
  end

  def down
    # The original migration owns this column.
  end
end
