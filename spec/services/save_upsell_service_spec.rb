# frozen_string_literal: true

require "spec_helper"

describe SaveUpsellService do
  let(:seller) { create(:user) }
  let(:product) { create(:product_with_digital_versions, user: seller, price_cents: 1000) }
  let(:other_product) { create(:product_with_digital_versions, user: seller, price_cents: 500) }

  def params(overrides = {})
    ActionController::Parameters.new(overrides)
  end

  describe "creating an upsell" do
    it "creates a version-change upsell with its upsell variants" do
      upsell = described_class.new(
        seller:,
        params: params(
          name: "Upgrade",
          text: "Upgrade now",
          description: "Better tier",
          product_id: product.external_id,
          upsell_variants: [{ selected_variant_id: product.alive_variants.first.external_id, offered_variant_id: product.alive_variants.second.external_id }],
        )
      ).perform

      expect(upsell).to be_persisted
      expect(upsell.name).to eq("Upgrade")
      expect(upsell.text).to eq("Upgrade now")
      expect(upsell.description).to eq("Better tier")
      expect(upsell.product).to eq(product)
      expect(upsell.variant).to be_nil
      expect(upsell.upsell_variants.length).to eq(1)
      expect(upsell.upsell_variants.first.selected_variant).to eq(product.alive_variants.first)
      expect(upsell.upsell_variants.first.offered_variant).to eq(product.alive_variants.second)
    end

    it "defaults cross_sell to false when the key is omitted on create" do
      upsell = described_class.new(
        seller:,
        params: params(name: "Upsell", product_id: product.external_id)
      ).perform

      expect(upsell).to be_persisted
      expect(upsell.cross_sell).to be(false)
    end

    it "persists whether the offer follows the version the buyer selected" do
      upsell = described_class.new(
        seller:,
        params: params(
          name: "Cross-sell",
          cross_sell: true,
          product_id: product.external_id,
          product_ids: [other_product.external_id],
          offer_matching_version: true,
        )
      ).perform

      expect(upsell).to be_persisted
      expect(upsell.offer_matching_version).to be(true)
    end

    it "creates a cross-sell with a discounted offer code and selected products" do
      upsell = described_class.new(
        seller:,
        params: params(
          name: "Cross-sell",
          cross_sell: true,
          replace_selected_products: true,
          product_id: product.external_id,
          variant_id: product.alive_variants.first.external_id,
          product_ids: [other_product.external_id],
          offer_code: { amount_cents: 200 },
        )
      ).perform

      expect(upsell).to be_persisted
      expect(upsell.cross_sell).to be(true)
      expect(upsell.replace_selected_products).to be(true)
      expect(upsell.variant).to eq(product.alive_variants.first)
      expect(upsell.selected_products).to eq([other_product])
      expect(upsell.offer_code.amount_cents).to eq(200)
      expect(upsell.offer_code.products).to eq([product])
    end

    it "does not persist an upsell with a variant from another product" do
      foreign_variant = create(:product_with_digital_versions).alive_variants.first
      upsell = described_class.new(
        seller:,
        params: params(
          name: "Invalid",
          cross_sell: true,
          product_id: product.external_id,
          variant_id: foreign_variant.external_id,
          product_ids: [other_product.external_id],
        )
      ).perform

      expect(upsell).not_to be_persisted
      expect(upsell.errors.full_messages).to include("The offered variant must belong to the offered product.")
    end
    it "returns an error instead of crashing when upsell_variants is an object" do
      upsell = described_class.new(
        seller:,
        params: params(
          name: "Upgrade",
          product_id: product.external_id,
          upsell_variants: { "0" => { selected_variant_id: product.alive_variants.first.external_id, offered_variant_id: product.alive_variants.second.external_id } },
        )
      ).perform

      expect(upsell).not_to be_persisted
      expect(upsell.errors.full_messages).to include("upsell_variants must be an array of variant mappings.")
    end
  end

  describe "updating an upsell" do
    let!(:upsell) { create(:upsell, seller:, product:, name: "Original", cross_sell: true) }

    it "updates the offer code and replaces it with a percentage discount" do
      described_class.new(seller:, params: params(product_id: product.external_id, offer_code: { amount_cents: 200 }), upsell:).perform
      expect(upsell.reload.offer_code.amount_cents).to eq(200)

      described_class.new(seller:, params: params(product_id: product.external_id, offer_code: { amount_percentage: 10 }), upsell:).perform
      expect(upsell.reload.offer_code.amount_cents).to be_nil
      expect(upsell.offer_code.amount_percentage).to eq(10)
    end

    it "removes the offer code when none is provided" do
      upsell.update!(offer_code: create(:offer_code, products: [product], user: seller))

      described_class.new(seller:, params: params(product_id: product.external_id), upsell:).perform
      expect(upsell.reload.offer_code).to be_nil
    end

    it "keeps scalar attributes that are not in the params" do
      described_class.new(seller:, params: params(product_id: product.external_id, name: "Renamed"), upsell:).perform
      expect(upsell.reload.name).to eq("Renamed")
      expect(upsell.text).to eq("Take advantage of this excellent offer!")
    end

    it "turns following the buyer's selected version on and off" do
      described_class.new(seller:, params: params(product_id: product.external_id, offer_matching_version: true), upsell:).perform
      expect(upsell.reload.offer_matching_version).to be(true)

      described_class.new(seller:, params: params(product_id: product.external_id, offer_matching_version: false), upsell:).perform
      expect(upsell.reload.offer_matching_version).to be(false)
    end

    it "re-activates a variant mapping that was previously removed" do
      versioned = create(:upsell, seller:, product:, name: "Versioned", cross_sell: false)
      first = product.alive_variants.first
      second = product.alive_variants.second
      create(:upsell_variant, upsell: versioned, selected_variant: first, offered_variant: second)

      described_class.new(seller:, params: params(product_id: product.external_id, upsell_variants: [{ selected_variant_id: second.external_id, offered_variant_id: first.external_id }]), upsell: versioned).perform
      expect(versioned.reload.upsell_variants.alive.map(&:selected_variant)).to eq([second])

      described_class.new(seller:, params: params(product_id: product.external_id, upsell_variants: [{ selected_variant_id: first.external_id, offered_variant_id: second.external_id }]), upsell: versioned).perform
      expect(versioned.reload.upsell_variants.alive.map(&:selected_variant)).to eq([first])
      expect(versioned.upsell_variants.alive.first.offered_variant).to eq(second)
    end

    it "rolls back the offer code's product reassignment when the save fails" do
      upsell.update!(offer_code: create(:offer_code, products: [product], user: seller, amount_cents: 100))

      described_class.new(
        seller:,
        params: params(product_id: other_product.external_id, offer_code: { amount_cents: 450 }),
        upsell:
      ).perform

      expect(upsell.errors).to be_present
      expect(upsell.reload.product).to eq(product)
      expect(upsell.offer_code.products).to eq([product])
      expect(upsell.offer_code.amount_cents).to eq(100)
    end

    it "reports an error when the save fails without adding one" do
      allow_any_instance_of(Upsell).to receive(:save).and_return(false)

      described_class.new(seller:, params: params(product_id: product.external_id, name: "Renamed"), upsell:).perform

      expect(upsell.errors).to be_present
      expect(upsell.reload.name).to eq("Original")
    end

    it "returns an error instead of crashing when upsell_variants is an object" do
      first = product.alive_variants.first
      second = product.alive_variants.second
      create(:upsell_variant, upsell:, selected_variant: first, offered_variant: second)

      described_class.new(
        seller:,
        params: params(
          product_id: product.external_id,
          upsell_variants: { "0" => { selected_variant_id: second.external_id, offered_variant_id: first.external_id } },
        ),
        upsell:
      ).perform

      expect(upsell.errors.full_messages).to include("upsell_variants must be an array of variant mappings.")
      expect(upsell.reload.upsell_variants.alive.map(&:selected_variant)).to eq([first])
    end

    [[{ amount_percentage: 10 }], { "0" => { amount_percentage: 10 } }].each do |offer_code|
      it "returns an error instead of crashing when offer_code is #{offer_code}" do
        described_class.new(seller:, params: params(name: "Renamed", product_id: product.external_id, offer_code:), upsell:).perform

        expect(upsell.errors.full_messages).to eq(["offer_code must be an object."])
        expect(upsell.reload).to have_attributes(name: "Original", offer_code: nil)
      end
    end

    it "saves without a discount when offer_code is empty" do
      described_class.new(seller:, params: params(name: "Renamed", product_id: product.external_id, offer_code: []), upsell:).perform

      expect(upsell.reload).to have_attributes(name: "Renamed", offer_code: nil)
    end
  end

  describe "offering an affiliated product" do
    let(:owner) { create(:user, name: "Owner") }
    let(:affiliated_product) { create(:product, user: owner, price_cents: 1000) }
    let!(:affiliate) { create(:direct_affiliate, seller: owner, affiliate_user: seller, affiliate_basis_points: 3000, products: [affiliated_product]) }
    let!(:owner_code) { create(:offer_code, user: owner, products: [affiliated_product], code: "half", amount_cents: nil, amount_percentage: 50) }

    before { Feature.activate_user(:affiliate_cross_sells, seller) }

    def save(upsell: nil, **overrides)
      described_class.new(
        seller:,
        upsell:,
        params: params(name: "Together", text: "Add this", cross_sell: true, product_id: affiliated_product.external_id, product_ids: [product.external_id], **overrides)
      ).perform
    end

    it "points the upsell at the owner's code" do
      upsell = save(offer_code: { code: "half" })

      expect(upsell.errors).to be_empty
      expect(upsell.reload).to have_attributes(product: affiliated_product, offer_code: owner_code)
    end

    it "rejects an amount or an unknown code" do
      [{ amount_percentage: 50 }, { code: "nope" }].each do |offer_code|
        upsell = save(offer_code:)
        expect(upsell.errors.full_messages).to eq(["Discount code not found. Enter one from Owner for this product."])
        expect(upsell).not_to be_persisted
      end
    end

    it "leaves the owner's code untouched when the discount is removed or the product changes" do
      upsell = save(offer_code: { code: "half" })
      save(upsell:, offer_code: nil)
      expect(upsell.reload.offer_code).to be_nil

      save(upsell:, offer_code: { code: "half" })
      save(upsell:, product_id: other_product.external_id, offer_code: { amount_percentage: 10 })
      expect(upsell.errors).to be_empty
      expect(upsell.reload.offer_code).to have_attributes(user: seller, amount_percentage: 10)
      expect(owner_code.reload).to have_attributes(deleted_at: nil, amount_percentage: 50, products: [affiliated_product])
    end

    it "retires the seller's own code when switching to an affiliated product" do
      upsell = save(product_id: other_product.external_id, offer_code: { amount_percentage: 10 })
      own_code = upsell.offer_code

      save(upsell:, offer_code: { code: "half" })
      expect(upsell.reload.offer_code).to eq(owner_code)
      expect(own_code.reload).to be_deleted
    end

    it "still edits the upsell after the affiliation ended" do
      upsell = save(offer_code: { code: "half" })
      affiliate.mark_deleted!

      save(upsell: Upsell.find(upsell.id), name: "Renamed", offer_code: { code: "half" })
      expect(upsell.reload).to have_attributes(name: "Renamed", offer_code: owner_code)
    end

    it "moves to the owner's new code when they delete and recreate it" do
      upsell = save(offer_code: { code: "half" })
      owner_code.mark_deleted!
      new_code = create(:offer_code, user: owner, products: [affiliated_product], code: "half", amount_cents: nil, amount_percentage: 40)

      save(upsell: Upsell.find(upsell.id), offer_code: { code: "half" })
      expect(upsell.reload.offer_code).to eq(new_code)
    end

    it "still edits the upsell after the owner deletes the code" do
      upsell = save(offer_code: { code: "half" })
      owner_code.mark_deleted!

      save(upsell: Upsell.find(upsell.id), name: "Renamed", offer_code: { code: "half" })
      expect(upsell.reload).to have_attributes(name: "Renamed", offer_code: owner_code)
    end

    it "says why a duplicate can't be saved after the affiliation ended" do
      save
      affiliate.mark_deleted!

      expect(save.errors.full_messages).to eq(["You can't offer this product. Choose another one."])
      expect(seller.upsells.count).to eq(1)
    end

    it "does not find the product when the feature is off" do
      Feature.deactivate_user(:affiliate_cross_sells, seller)

      expect { save }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "requesting another seller's product" do
    let(:owner) { create(:user, name: "Owner") }
    let(:requested_product) { create(:product, user: owner, price_cents: 1000) }

    before { Feature.activate_user(:affiliate_cross_sells, seller) }

    def save(upsell: nil, affiliate_request: { product_url: requested_product.long_url, commission_percentage: 30 }, **overrides)
      described_class.new(
        seller:,
        upsell:,
        params: params(name: "Together", text: "Add this", cross_sell: true, product_ids: [product.external_id], **overrides),
        affiliate_request:
      ).perform
    end

    it "saves the upsell with a request, and offers it once the owner approves" do
      upsell = save
      expect(upsell.errors).to be_empty
      expect(upsell.reload).to have_attributes(product: requested_product, affiliate_offer_terms: { status: "pending", commission_percentage: 30 }, offerable?: false)

      owner.affiliate_requests.last.approve!
      expect(Upsell.find(upsell.id)).to have_attributes(affiliate_offer_terms: { status: "active", commission_percentage: 30 }, offerable?: true)
    end

    it "offers the product at the URL, whatever product_id says" do
      expect(save(product_id: create(:product, user: owner).external_id).product).to eq(requested_product)
    end

    it "saves neither an affiliate request nor an upsell for a banned product" do
      requested_product.update!(banned_at: Time.current)

      expect do
        expect(save.errors).to be_present
      end.to not_change(AffiliateRequest, :count).and not_change(Upsell, :count)
    end

    it "sends no request when the upsell can't be saved" do
      expect do
        upsell = save(offer_code: { code: "nope" })
        expect(upsell.errors.full_messages).to eq(["Discount code not found. Enter one from Owner for this product."])
      end.to not_change(AffiliateRequest, :count).and not_change(Upsell, :count)
    end

    it "saves nothing when the request can't be sent" do
      expect do
        upsell = save(affiliate_request: { product_url: requested_product.long_url, commission_percentage: 90 })
        expect(upsell.errors.full_messages).to eq(["Enter a commission between 1% and 75%."])
        expect(save(affiliate_request: { product_url: "https://example.org" }).errors).to be_present
        expect(save(cross_sell: false).errors.full_messages).to eq(["Another seller's product can only be offered in a cross-sell."])
      end.to not_change(AffiliateRequest, :count).and not_change(Upsell, :count)
    end

    it "saves a duplicate that waits for the same answer" do
      save

      duplicate = save(affiliate_request: nil, product_id: requested_product.external_id)
      expect(duplicate).to be_persisted
      expect(duplicate.affiliate_offer_terms).to include(status: "pending")
      expect(owner.affiliate_requests.count).to eq(1)
    end

    it "moves an existing upsell to the requested product" do
      upsell = save(affiliate_request: nil, product_id: other_product.external_id)

      expect(save(upsell:).errors).to be_empty
      expect(upsell.reload).to have_attributes(product: requested_product, affiliate_offer_terms: a_hash_including(status: "pending"))
    end

    it "is live at once when the owner approves affiliates automatically at a published rate" do
      Feature.activate_user(:auto_approve_affiliates, owner)
      create(:self_service_affiliate_product, enabled: true, seller: owner, product: requested_product, affiliate_basis_points: 1250)

      expect do
        refused = save
        expect(refused.errors.first.options[:field]).to eq(:commission_percentage)
      end.to not_change(AffiliateRequest, :count).and not_change(Upsell, :count)

      upsell = save(affiliate_request: { product_url: requested_product.long_url, commission_percentage: 12.5 })
      expect(Upsell.find(upsell.id)).to have_attributes(offerable?: true, affiliate_offer_terms: { status: "active", commission_percentage: 12.5 })
    end
  end
end
