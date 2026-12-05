# frozen_string_literal: true

describe FollowedCreatorsPresenter do
  describe ".library_props" do
    it "returns one row per creator, linking to the store" do
      creator = create(:named_user, name: "Seller Name")

      props = described_class.library_props(creators: [creator])

      expect(props).to eq(
        [
          {
            id: creator.external_id,
            name: creator.name_or_username,
            profile_url: creator.profile_url(recommended_by: "library"),
            avatar_url: creator.avatar_url,
          }
        ]
      )
    end
  end
end
