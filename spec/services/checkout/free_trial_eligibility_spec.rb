# frozen_string_literal: true

describe Checkout::FreeTrialEligibility do
  let(:product) { create(:membership_product, free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week) }
  let(:buyer) { create(:user) }

  def lapse_membership_for(member, email: member.email, **ended)
    subscription = create(:subscription, link: product, user: member)
    create(:purchase, link: product, purchaser: member, email:, subscription:,
                      is_original_subscription_purchase: true, is_free_trial_purchase: true,
                      price_cents: product.price_cents,
                      variant_attributes: product.tiers.to_a)
    subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, cancelled_by_buyer: true, **ended)
  end

  it "offers the trial to a first-time buyer, signed in or not" do
    expect(described_class.available?(product:, buyer:, email: buyer.email)).to be(true)
    expect(described_class.available?(product:, buyer: nil, email: buyer.email)).to be(true)
    expect(described_class.available?(product:, buyer: nil, email: nil)).to be(true)
  end

  it "keeps the trial when the earlier membership cannot be restarted" do
    lapse_membership_for(buyer, ended_at: 1.day.ago)
    admin_cancelled_buyer = create(:user)
    lapse_membership_for(admin_cancelled_buyer, cancelled_by_buyer: false, cancelled_by_admin: true)

    expect(described_class.available?(product:, buyer:, email: buyer.email)).to be(true)
    expect(described_class.available?(product:, buyer: nil, email: buyer.email)).to be(true)
    expect(described_class.available?(product:, buyer: admin_cancelled_buyer, email: admin_cancelled_buyer.email)).to be(true)
  end

  it "does not offer a second trial after the first ended without a paid charge" do
    sub = create(:subscription, link: product, user: buyer)
    create(:free_trial_membership_purchase, link: product, subscription: sub, purchaser: buyer, email: buyer.email)
    sub.update!(cancelled_at: 2.days.ago, deactivated_at: 2.days.ago, ended_at: 2.days.ago)

    expect(described_class.quote(product:, buyer:, email: nil)).to eq(:paid)
    expect(described_class.available?(product:, buyer:, email: buyer.email)).to be(false)
    expect(described_class.quote(product:, buyer:, email: buyer.email, force_new_subscription: true)).to eq(:paid)
    expect(described_class.quote(product:, buyer: nil, email: buyer.email)).to eq(:trial)
  end

  it "never offers a trial on a product without one" do
    product.update!(free_trial_enabled: false)

    expect(described_class.available?(product:, buyer:, email: buyer.email)).to be(false)
  end

  it "does not offer another trial to a signed-in lapsed member unless they explicitly start a new subscription" do
    lapse_membership_for(buyer)

    expect(described_class.available?(product:, buyer:, email: buyer.email)).to be(false)
    expect(described_class.available?(product:, buyer:, email: buyer.email, force_new_subscription: true)).to be(true)
  end

  it "uses the checkout email for a guest and the account for a signed-in buyer" do
    lapse_membership_for(buyer)
    other_buyer = create(:user)

    expect(described_class.available?(product:, buyer: nil, email: buyer.email.upcase)).to be(false)
    expect(described_class.available?(product:, buyer: nil, email: other_buyer.email)).to be(true)
    expect(described_class.available?(product:, buyer: other_buyer, email: buyer.email)).to be(true)
  end

  describe ".quote_available?" do
    let(:subscription) { Subscription.last }
    let(:verifier) { ->(sub) { sub == subscription } }

    before { lapse_membership_for(buyer) }

    it "does not let a guest's typed email change the quote" do
      expect(described_class.quote_available?(product:, buyer: nil, email: buyer.email)).to be(true)
      expect(described_class.quote_available?(product:, buyer: nil, email: buyer.email, manage_cookie_verifier: ->(_) { false })).to be(true)
    end

    it "withdraws the trial for a guest whose manage-membership cookie proves the membership" do
      expect(described_class.quote_available?(product:, buyer: nil, email: buyer.email, manage_cookie_verifier: verifier)).to be(false)
    end

    it "uses the account for a signed-in buyer" do
      expect(described_class.quote_available?(product:, buyer:, email: nil)).to be(false)
      expect(described_class.quote_available?(product:, buyer:, email: nil, force_new_subscription: true)).to be(true)
    end
  end

  describe ".unverified_guest_restart?" do
    before { lapse_membership_for(buyer) }

    it "is true only for a guest whose email matches a membership they have not proved" do
      expect(described_class.unverified_guest_restart?(product:, buyer: nil, email: buyer.email)).to be(true)
      expect(described_class.unverified_guest_restart?(product:, buyer: nil, email: buyer.email, manage_cookie_verifier: ->(_) { true })).to be(false)
      expect(described_class.unverified_guest_restart?(product:, buyer: nil, email: create(:user).email)).to be(false)
      expect(described_class.unverified_guest_restart?(product:, buyer:, email: buyer.email)).to be(false)
    end
  end
end
