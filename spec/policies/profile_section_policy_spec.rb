# frozen_string_literal: true

require "spec_helper"

describe ProfileSectionPolicy do
  subject { described_class }

  let(:seller) { create(:named_seller) }
  let(:marketing_for_seller) { create(:user) }
  let(:support_for_seller) { create(:user) }

  before do
    create(:team_membership, user: marketing_for_seller, seller:, role: TeamMembership::ROLE_MARKETING)
    create(:team_membership, user: support_for_seller, seller:, role: TeamMembership::ROLE_SUPPORT)
  end

  permissions :create?, :update?, :destroy? do
    it "grants access to the owner and to marketing" do
      expect(subject).to permit(SellerContext.new(user: seller, seller:), SellerProfileSection)
      expect(subject).to permit(SellerContext.new(user: marketing_for_seller, seller:), SellerProfileSection)
    end

    it "denies access to support" do
      expect(subject).not_to permit(SellerContext.new(user: support_for_seller, seller:), SellerProfileSection)
    end
  end

  it "lets the editor save a posts section's layout" do
    policy = described_class.new(SellerContext.new(user: seller, seller:), SellerProfileSection)

    expect(policy.permitted_attributes_for_update).to include(:layout)
    expect(policy.permitted_attributes_for_create).to include(:layout)
  end
end
