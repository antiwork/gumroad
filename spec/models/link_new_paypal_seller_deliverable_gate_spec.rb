# frozen_string_literal: true

require "spec_helper"

describe Link, "deliverable gate for new PayPal sellers" do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, draft: true, purchase_disabled_at: Time.current) }

  before do
    Feature.activate_user(:new_paypal_seller_deliverable_gate, seller)
    create(:merchant_account_paypal, user: seller)
  end

  def expect_held
    expect(product.publish_precheck_error).to eq(Link::MISSING_DELIVERABLE_MESSAGE)
    expect { product.publish! }.to raise_error(Link::LinkInvalid, Link::MISSING_DELIVERABLE_MESSAGE)
    expect(product.reload).to be_draft
  end

  def expect_published
    product.publish!
    expect(product.reload).to be_published
  end

  it "rejects a sales hold before it checks storage" do
    create(:product_sales_hold, product:)
    expect(product).not_to receive(:publish_deliverable_error)

    expect { product.publish! }.to raise_error(Link::LinkInvalid)
  end

  it "holds the first publish of a paid product with nothing to deliver" do
    expect_held
  end

  it "holds a product whose Content tab has only the editor's blank placeholder" do
    create(:rich_content, entity: product, description: [{ "type" => "paragraph" }])

    expect_held
  end

  it "holds a $0 product, because buyers can name a price on it" do
    product.update!(price_cents: 0)
    expect(product).to be_customizable_price

    expect_held
  end

  context "with a membership" do
    let(:product) { create(:membership_product_with_preset_tiered_pricing, user: seller, draft: true, purchase_disabled_at: Time.current) }

    it "holds paid tiers with nothing to deliver" do
      expect_held
    end
  end

  it "holds a draft with an unfinished upload" do
    create(:product_file, link: product, analyze_completed: false)
    allow_any_instance_of(ProductFile).to receive(:stored_file_present?).and_return(false)

    expect_held
  end

  it "asks the seller to retry when the file check runs out of time" do
    stub_const("ContentModeration::ModerateRecordService::STORAGE_CHECK_TIME_BUDGET_SECONDS", 0)
    create(:product_file, link: product, analyze_completed: false)
    expect_any_instance_of(ProductFile).not_to receive(:stored_file_present?)

    expect { product.publish! }.to raise_error(Link::LinkInvalid, "We couldn't verify your files. Check that the upload finished or add text on the Content tab, then try again.")
    expect(product.reload).to be_draft
  end

  it "holds a draft with only a page title" do
    create(:rich_content, entity: product, title: "Welcome", description: [{ "type" => "paragraph" }])

    expect_held
  end

  it "holds a copy with chat enabled but no active community" do
    product.update!(community_chat_enabled: true)

    expect_held
  end

  context "with a preorder" do
    let!(:preorder) { create(:preorder_link, link: product, release_at: 2.days.from_now) }

    before do
      product.update!(is_in_preorder_state: true)
      expect_published
      preorder.is_being_manually_released_by_the_seller = true
    end

    it "does not charge buyers for a blank page" do
      create(:rich_content, entity: product, description: [{ "type" => "paragraph" }])
      expect(product.reload.has_content?).to be(true)
      expect(ChargeSuccessfulPreordersWorker).not_to receive(:perform_in)

      expect(preorder.release!).to be(false)
      expect(preorder.errors[:deliverable].first).to include("before you release this pre-order")
      expect(product.reload.is_in_preorder_state?).to be(true)
    end

    it "does not charge buyers for a missing file" do
      file = create(:product_file, link: product, analyze_completed: false)
      create(:rich_content, entity: product, description: [{ "type" => "fileEmbed", "attrs" => { "id" => file.external_id } }])
      allow_any_instance_of(ProductFile).to receive(:stored_file_present?).and_return(false)
      expect(ChargeSuccessfulPreordersWorker).not_to receive(:perform_in)

      expect(preorder.release!).to be(false)
      expect(preorder.reload).to be_unreleased
    end

    it "uses the seller's age at first publication even if release comes after day 30" do
      create(:rich_content, entity: product, description: [{ "type" => "paragraph" }])
      preorder.is_being_manually_released_by_the_seller = false
      expect(ChargeSuccessfulPreordersWorker).not_to receive(:perform_in)

      travel_to 31.days.from_now do
        expect(preorder.release!).to be(false)
        expect(preorder.errors[:deliverable].first).to include("before you release this pre-order")
      end
    end

    it "can release once the seller adds text" do
      create(:rich_content, entity: product, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "A book for the buyer" }] }])

      expect(preorder.release!).to be(true)
      expect(preorder.reload).to be_released
    end
  end

  it "allows a tip jar without files" do
    product.update!(native_type: Link::NATIVE_TYPE_COFFEE)

    expect_published
  end

  it "publishes once a file is attached" do
    create(:product_file, link: product, analyze_completed: true)

    expect_published
  end

  it "publishes when a variant holds the file" do
    variant = create(:variant, variant_category: create(:variant_category, link: product))
    variant.product_files << create(:product_file, link: product, analyze_completed: true)

    expect_published
  end

  context "with separate pages for each version" do
    let!(:variant) { create(:variant, variant_category: create(:variant_category, link: product)) }
    let(:lesson) { [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Lesson one" }] }] }

    before { product.update!(has_same_rich_content_for_all_variants: false) }

    it "ignores text on the hidden product page" do
      create(:rich_content, entity: product, description: lesson)

      expect_held
    end

    it "ignores files that no version delivers" do
      create(:product_file, link: product, analyze_completed: true)

      expect_held
    end

    it "accepts a stored file on a version page" do
      variant.product_files << create(:product_file, link: product, analyze_completed: true)

      expect_published
    end

    it "accepts text on a version page" do
      create(:rich_content, entity: variant, description: lesson)

      expect_published
    end

    it "accepts product text when versions share the page" do
      product.update!(has_same_rich_content_for_all_variants: true)
      create(:rich_content, entity: product, description: lesson)

      expect_published
    end
  end

  it "publishes once the Content tab has text" do
    create(:rich_content, entity: product, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Your license key is on this page." }] }])

    expect_published
  end

  context "with a bundle" do
    let(:product) { create(:product, :bundle, user: seller, draft: true, purchase_disabled_at: Time.current) }

    it "asks for products when the bundle is empty" do
      product.bundle_products.update_all(deleted_at: Time.current)
      create(:product_file, link: product, analyze_completed: false)
      expect_any_instance_of(ProductFile).not_to receive(:stored_file_present?)

      expect { product.reload.publish! }.to raise_error(Link::LinkInvalid, "Add a product to this bundle on the Content tab before you publish.")
      expect(product.reload).to be_draft
    end

    it "publishes, because it delivers its component products" do
      expect_published
    end
  end

  it "publishes when buyers get the product's community chat" do
    product.toggle_community_chat!(true)

    expect_published
  end

  it "publishes for a seller without a connected PayPal account" do
    seller.merchant_accounts.each(&:mark_deleted!)

    expect_published
  end

  it "publishes for an account older than the new-seller period" do
    seller.update!(created_at: (Link::NEW_PAYPAL_SELLER_PERIOD + 1.day).ago)

    expect_published
  end

  it "lets a listing that was already live go live again" do
    product.update!(draft: false)

    expect_published
  end

  it "publishes while the flag is off" do
    Feature.deactivate_user(:new_paypal_seller_deliverable_gate, seller)

    expect_published
  end
end
