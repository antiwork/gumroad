# frozen_string_literal: true

# The creators a buyer follows, in the shape the Library's Following tab renders. One row per
# creator, linking to their store, so a buyer can get back to a store they have not bought from.
class FollowedCreatorsPresenter
  def self.library_props(creators:)
    creators.map do |creator|
      {
        id: creator.external_id,
        name: creator.name_or_username,
        profile_url: creator.profile_url(recommended_by: "library"),
        avatar_url: creator.avatar_url,
      }
    end
  end
end
