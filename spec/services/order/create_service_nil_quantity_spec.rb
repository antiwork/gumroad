# frozen_string_literal: false

describe Order::CreateService do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 5_00) }

  let(:params) do
    {
      email: "buyer@gumroad.com",
      browser_guid: SecureRandom.uuid,
      ip_address: "0.0.0.0",
      session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
      is_mobile: false,
      line_items: [
        {
          uid: "unique-id-0",
          permalink: product.unique_permalink,
          perceived_price_cents: product.price_cents,
          # A line item that names `quantity` but submits null used to reach the purchase
          # with a nil quantity and blow up while pricing it.
          quantity: nil,
        }
      ]
    }
  end

  it "falls back to one unit when a submitted quantity is blank" do
    Order::CreateService.new(params:).perform
    expect(Purchase.last.quantity).to eq(1)
  end
end
