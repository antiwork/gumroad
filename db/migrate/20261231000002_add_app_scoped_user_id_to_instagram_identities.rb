# frozen_string_literal: true

# Meta's deauthorize and data-deletion signed requests carry a user id that is not
# necessarily the Instagram professional account id. Under Unified Login the login token
# belongs to the seller's business system user, so `/me` returns an app-scoped id; Meta's
# data-deletion guide describes that app-scoped id, and no doc says which one the Instagram
# callbacks receive. Store both so a callback matches whichever one arrives.
class AddAppScopedUserIdToInstagramIdentities < ActiveRecord::Migration[7.1]
  def change
    add_column :user_instagram_identities, :app_scoped_user_id, :string
    add_column :social_connect_verifications, :app_scoped_uid, :string
    add_index :user_instagram_identities, :app_scoped_user_id
    add_index :social_connect_verifications, :app_scoped_uid
  end
end
