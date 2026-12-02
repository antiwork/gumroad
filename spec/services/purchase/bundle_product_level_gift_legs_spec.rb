# frozen_string_literal: true

# A gifted bundle gets one Gift row per bundle product, built from the bundle-level Gift's own
# attributes while that row is still in_progress; these specs pin the child rows to their own legs.
describe "gifted bundle product-level gift legs" do
  let(:seller) { create(:named_seller) }
  let(:bundle) { create(:product, :bundle, user: seller) }
  let(:gifter_email) { "gifter@example.com" }
  let(:giftee_email) { "giftee@example.com" }

  let(:gifter_purchase) do
    create(:purchase, link: bundle, seller:, purchase_state: "in_progress",
                      is_gift_sender_purchase: true, email: gifter_email)
  end
  let(:giftee_purchase) do
    create(:purchase, link: bundle, seller:, purchase_state: "in_progress",
                      is_gift_receiver_purchase: true, email: giftee_email,
                      price_cents: 0, stripe_transaction_id: nil, merchant_account: nil)
  end
  let!(:bundle_level_gift) do
    create(:gift, link: bundle, gifter_purchase:, giftee_purchase:,
                  gifter_email:, giftee_email:)
  end

  it "settles every product-level gift once both child legs have succeeded" do
    # Fresh instances, like the ones the charge webhook and the giftee sync work with.
    gifter = gifter_purchase.reload
    giftee = giftee_purchase.reload

    # Production order (Purchase::BaseService#handle_purchase_success): the giftee leg completes
    # first, then the gifter's own success builds the bundle children.
    giftee.update_balance_and_mark_successful!
    Purchase::MarkSuccessfulService.new(gifter).perform

    expect(bundle_level_gift.reload.state).to eq("successful")
    expect(gifter.product_purchases.count).to eq(bundle.bundle_products.alive.count)

    gifter.product_purchases.each do |child_purchase|
      child_gift = child_purchase.reload.gift

      expect(child_gift).to be_present
      expect(child_gift.giftee_purchase).to be_present
      expect(child_gift.giftee_purchase.purchase_state).to eq("gift_receiver_purchase_successful")
      # Both child legs are done, so the child Gift must not stay in_progress forever.
      expect(child_gift.state).to eq("successful")
    end
  end
end
