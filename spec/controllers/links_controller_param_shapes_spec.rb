# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let!(:product) { create(:product_with_pdf_file, user: seller) }

  before do
    allow(ErrorNotifier).to receive(:notify)
    sign_in seller
  end

  def form_put(params)
    put :update, params: { id: product.unique_permalink, name: "Renamed" }.merge(params)
  end

  def kept_files
    product.alive_product_files.map { |file| { id: file.external_id, url: file.url } }
  end

  def saved_files_param
    { "0" => { id: product.alive_product_files.first.external_id, url: product.alive_product_files.first.url } }
  end

  def json_put(params)
    put :update, params: { id: product.unique_permalink, name: "Renamed" }.merge(params), as: :json
  end

  # `file_attributes` is a list of objects. A form post with `file_attributes[0][name]=...`
  # arrives as {"0" => {...}}, which `permit` keeps as ActionController::Parameters; the
  # save then called `.map` on it and answered the generic catch-all 422.
  it "folds a keyed file_attributes mapping from a form post into a list" do
    form_put(file_attributes: { "0" => { name: "Length" } }, files: kept_files)

    expect(response).to be_successful
    expect(product.reload.removed_file_info_attributes).to eq([:Size])
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "keeps saved custom attributes when a form contains an invalid entry" do
    form_put(custom_attributes: { "0" => { name: "a", value: "b" } })

    expect(response).to be_successful
    expect(product.reload.custom_attributes).to eq([{ "name" => "a", "value" => "b" }])
    expect(ErrorNotifier).not_to have_received(:notify)

    form_put(custom_attributes: { "0" => "x" })

    expect(ErrorNotifier).not_to have_received(:notify)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(product.reload.custom_attributes).to eq([{ "name" => "a", "value" => "b" }])
  end

  it "folds keyed variants and rich_content mappings from a form post" do
    form_put(variants: { "0" => { name: "A" } })
    expect(response).to be_successful
    expect(product.reload.alive_variants.map(&:name)).to eq(["A"])

    form_put(rich_content: { "0" => { title: "Page", description: { type: "doc", content: [{ type: "paragraph" }] } } })
    expect(response).to be_successful
    expect(product.reload.alive_rich_contents.map(&:title)).to eq(["Page"])
  end

  it "keeps other files when a client sends a single file instead of a list" do
    Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
    create(:product_file, link: product)
    original = product.reload.alive_product_files.pluck(:id)
    expect(original.length).to eq(2)

    form_put(files: kept_files.first)

    expect(product.reload.alive_product_files.pluck(:id)).to match_array(original)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "folds keyed files and public_files mappings from a form post" do
    form_put(files: saved_files_param)
    expect(response).to be_successful
    expect(product.reload.alive_product_files.count).to eq(1)

    form_put(public_files: { "0" => { id: "x", name: "n", status: { type: "saved" } } })
    expect(ErrorNotifier).not_to have_received(:notify)
    expect(response).to be_successful
  end

  [true, { version: 2 }, "2abc", "2"].each do |version|
    it "uses one provenance version for the JSON value #{version.inspect}" do
      json_put(rich_content_provenance_version: version, files: kept_files)

      expect(ErrorNotifier).not_to have_received(:notify)
      expect(response).to be_successful
      expect(controller.send(:rich_content_provenance_aware_request?)).to eq(version == "2")
    end
  end

  ["x", { unknown: "x" }].each do |entry|
    it "keeps version pages when an invalid page would be filtered out: #{entry.inspect}" do
      Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
      category = create(:variant_category, link: product)
      variant = create(:variant, variant_category: category, name: "A")
      page = create(:rich_content, entity: variant, description: [{ "type" => "paragraph" }])
      other = create(:rich_content, entity: variant, title: "Other", description: [{ "type" => "paragraph" }])
      pages = [{ id: page.external_id, title: "First", description: { type: "doc", content: page.description } }, entry]
      variants = [{ id: variant.external_id, name: variant.name, rich_content: pages }]

      json_put(variants:, files: kept_files, has_same_rich_content_for_all_variants: false)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(ErrorNotifier).not_to have_received(:notify)
      expect(variant.reload.alive_rich_contents.pluck(:id)).to match_array([page.id, other.id])
    end
  end

  it "keeps saved version text when a blank document omits the content list" do
    Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
    category = create(:variant_category, link: product)
    variant = create(:variant, variant_category: category, name: "A")
    body = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Version A" }] }]
    page = create(:rich_content, entity: variant, title: "Page", description: body)
    pages = [{ id: page.external_id, title: page.title, description: { type: "doc" } }]
    variants = [{ id: variant.external_id, name: variant.name, rich_content: pages }]

    json_put(variants:, files: kept_files, has_same_rich_content_for_all_variants: false)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error_message"]).to include("Copy your edits before refreshing")
    expect(variant.reload.alive_rich_contents.sole).to have_attributes(id: page.id, description: body)
  end

  it "checks for saved content after locking the product" do
    page = create(:rich_content, entity: product, title: "Empty", description: [])
    body = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Saved by another tab" }] }]
    # Another save commits after parameter filtering but before this transaction starts.
    allow(controller).to receive(:custom_html_update?).and_wrap_original do |method|
      method.call.tap { page.update!(description: body) }
    end

    json_put(rich_content: [{ id: page.external_id, title: page.title, description: { type: "doc" } }], files: kept_files)

    expect(page.reload.description).to eq(body)
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "does not clear a saved page when the request omits the description" do
    body = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Keep this" }] }]
    page = create(:rich_content, entity: product, title: "Page", description: body)

    json_put(rich_content: [{ id: page.external_id, title: page.title }], files: kept_files)

    expect(page.reload.description).to eq(body)
    expect(response).to have_http_status(:unprocessable_entity)
  end

  [[], { type: "doc" }].each do |description|
    it "lets an old editor resubmit a titled blank page with a new client ID and #{description.inspect}" do
      Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
      page = create(:rich_content, entity: product, title: "Empty", description: [])

      json_put(rich_content: [{ id: SecureRandom.uuid, title: page.title, description: }], files: kept_files)

      expect(response).to be_successful
      expect(product.reload.alive_rich_contents.sole).to have_attributes(title: page.title, description: [])
    end
  end

  it "does not let a new blank page remove a different titled page" do
    Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
    page = create(:rich_content, entity: product, title: "Keep this title", description: [])

    json_put(rich_content: [{ id: SecureRandom.uuid, title: "New chapter", description: [] }], files: kept_files)

    expect(product.reload.alive_rich_contents.sole).to eq(page)
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "does not let an empty paragraph replace a different titled page" do
    Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
    content = [{ "type" => "paragraph" }]
    page = create(:rich_content, entity: product, title: "Keep this title", description: content)
    replacement = { id: SecureRandom.uuid, title: "New chapter", description: { type: "doc", content: } }

    json_put(rich_content: [replacement], files: kept_files)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(product.reload.alive_rich_contents.sole).to have_attributes(id: page.id, title: "Keep this title")
  end

  it "lets an editor replace a blank body with an empty paragraph under the same title" do
    Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
    page = create(:rich_content, entity: product, title: "Chapter", description: [])
    content = [{ "type" => "paragraph" }]
    replacement = { id: SecureRandom.uuid, title: page.title, description: { type: "doc", content: } }

    json_put(rich_content: [replacement], files: kept_files)

    expect(response).to be_successful
    expect(product.reload.alive_rich_contents.sole).to have_attributes(title: "Chapter", description: content)
  end

  it "accepts an empty list of stored nodes on a blank page" do
    page = create(:rich_content, entity: product, title: "Empty", description: [])
    json_put(rich_content: [{ id: page.external_id, title: "New title", description: [] }], files: kept_files)

    expect(response).to be_successful
    expect(page.reload).to have_attributes(title: "New title", description: [])
  end

  it "accepts a blank ProseMirror document without a content key on an empty page" do
    page = create(:rich_content, entity: product, title: "Empty", description: [])

    json_put(rich_content: [{ id: page.external_id, title: "New title", description: { type: "doc" } }], files: kept_files)

    expect(response).to be_successful
    expect(page.reload).to have_attributes(title: "New title", description: [])
  end

  it "rejects non-object pages and variants before the save" do
    [:variants, :rich_content].each do |key|
      json_put(key => ["x"])

      expect(response).to have_http_status(:unprocessable_entity)
      expect(ErrorNotifier).not_to have_received(:notify)
    end
  end

  it "keeps files when a mixed list would drop an invalid entry" do
    original = product.alive_product_files.pluck(:id)
    json_put(files: [*kept_files, "x"])

    expect(response).to have_http_status(:unprocessable_entity)
    expect(product.reload.alive_product_files.pluck(:id)).to eq(original)
  end

  it "orders numbered content nodes from a form" do
    content = { "1" => { type: "paragraph" }, "0" => { type: "heading" } }
    form_put(rich_content: { "0" => { title: "Page", description: { type: "doc", content: } } })

    expect(response).to be_successful
    expect(product.reload.alive_rich_contents.first.description.pluck("type")).to eq(%w[heading paragraph])
  end

  it "ignores a disabled discount setting" do
    Feature.deactivate_user(:cancellation_discounts, seller)
    json_put(cancellation_discount: "x", files: kept_files)

    expect(response).to be_successful
  end

  it "does not raise for a page whose description is not an object" do
    json_put(rich_content: [{ title: "Page", description: "hello" }])

    expect(ErrorNotifier).not_to have_received(:notify)
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "still answers a clean validation error for a description whose content is a string" do
    json_put(rich_content: [{ title: "Page", description: { type: "doc", content: "hello" } }])

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error_message"]).to include("Content is invalid")
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "refuses a non-object integrations or variants integrations payload" do
    json_put(integrations: [{ discord: { keep_inactive_members: false } }])

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error_message"]).to eq("Integrations must be sent as an object.")
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "accepts the editor's null values for disconnected providers" do
    json_put(integrations: { discord: nil, circle: nil, google_calendar: nil }, files: kept_files)

    expect(response).to be_successful
    expect(product.reload.active_integrations).to be_empty
  end

  it "rejects empty integration details without notifying an exception" do
    json_put(integrations: { discord: { integration_details: {} } }, files: kept_files)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error_message"]).to include("Integration details")
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  it "counts keyed product and version pages for the rewrite check" do
    body = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "One" }] }]
    page = { title: "Page", description: { type: "doc", content: body } }
    form_put(rich_content: { "0" => page }, variants: { "0" => { name: "A", rich_content: { "0" => page } } })

    expect(controller.send(:payload_page_descriptions)).to eq([body, body])
    expect(controller.send(:submitted_page_count)).to eq(2)
    expect(controller.send(:deletion_guard_diagnostics)[:submitted_variant_count]).to eq(1)
  end

  [nil, { unknown: { enabled: true } }].each do |settings|
    it "keeps active integrations when the settings are #{settings.inspect}" do
      Feature.deactivate_user(Product::SaveContract::FEATURE_NAME, seller)
      integration = create(:discord_integration)
      product.active_integrations << integration
      expect_any_instance_of(DiscordIntegration).not_to receive(:disconnect!)

      json_put(integrations: settings, files: kept_files)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(product.reload.active_integrations).to include(integration)
    end
  end

  it "accepts a retired null provider alongside current settings" do
    json_put(integrations: { discord: nil, retired: nil }, files: kept_files)

    expect(response).to be_successful
  end

  it "rejects an empty provider without disconnecting the existing integration" do
    integration = create(:discord_integration)
    product.active_integrations << integration
    allow_any_instance_of(DiscordIntegration).to receive(:disconnect!).and_return(true)

    json_put(integrations: { discord: {} }, files: kept_files)

    expect(product.reload.active_integrations).to include(integration)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  context "with an existing cancellation discount" do
    let(:product) { create(:membership_product, user: seller) }
    let(:variants) { product.tiers.map { |tier| { id: tier.external_id, name: tier.name, rich_content: [] } } }
    let!(:offer) { create(:percentage_cancellation_discount_offer_code, user: seller, products: [product], amount_percentage: 1) }

    before { Feature.activate_user(:cancellation_discounts, seller) }

    ["x", {}, { discount: "x" }, { discount: nil }, { discount: {} }, { discount: { unknown: "x" } }].each do |value|
      it "preserves the discount when the editor sends #{value.inspect}" do
        json_put(cancellation_discount: value, variants:)

        expect(offer.reload.deleted_at).to be_nil
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error_message"]).to include("Cancellation discount")
      end
    end

    [
      { type: "percent", percents: "x" },
      { type: "fixed", cents: "x" },
      { type: "fixed", cents: "100abc" },
      { type: "fixed", cents: 2**31 },
      { type: "percent", cents: 5 },
      { type: "other", percents: 5 },
    ].each do |discount|
      it "rejects #{discount.inspect} without replacing the discount" do
        json_put(cancellation_discount: { discount: }, variants:)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error_message"]).to include("Cancellation discount")
        expect(offer.reload).to have_attributes(deleted_at: nil, amount_percentage: 1, amount_cents: nil)
      end
    end

    it "keeps the time limit when the duration is a list" do
      offer.update!(duration_in_billing_cycles: 3)
      json_put(cancellation_discount: { discount: { type: "percent", percents: 1 }, duration_in_billing_cycles: [1] }, variants:)

      expect(offer.reload.duration_in_billing_cycles).to eq(3)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "leaves the discount alone when the editor omits it" do
      json_put(variants:)

      expect(response).to be_successful
      expect(offer.reload.deleted_at).to be_nil
    end

    it "removes the discount when the editor sends null" do
      json_put(cancellation_discount: nil, variants:)

      expect(response).to be_successful
      expect(offer.reload.deleted_at).to be_present
    end
  end

  it "keeps stored nodes when a client sends them without a document wrapper" do
    body = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Keep me" }] }]
    page = create(:rich_content, entity: product, title: "Page", description: body)

    json_put(rich_content: [{ id: page.external_id, title: "New title", description: body }], files: kept_files)

    expect(response).to be_successful
    expect(page.reload.title).to eq("New title")
    expect(page.description).to eq(body)
  end

  it "allows a new blank page with a client ID" do
    json_put(rich_content: [{ id: SecureRandom.uuid, title: "New page", description: nil }], files: kept_files)

    expect(response).to be_successful
    expect(product.reload.alive_rich_contents.pluck(:title)).to eq(["New page"])
  end

  [[], {}, nil, ["bad"], { type: "doc" }, { type: "doc", content: nil }].each do |description|
    it "keeps the saved page when the description is #{description.inspect}" do
      body = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Keep me" }] }]
      page = create(:rich_content, entity: product, title: "Page", description: body)

      json_put(rich_content: [{ id: page.external_id, title: page.title, description: }], files: kept_files)

      expect(page.reload.description).to eq(body)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ErrorNotifier).not_to have_received(:notify)
    end
  end

  [[{ type: "saved" }], {}].each do |status|
    it "keeps the public file when the status is #{status.inspect}" do
      file = create(:public_file, :with_audio, resource: product)
      content = %(<public-file-embed id="#{file.public_id}"></public-file-embed>)
      product.update!(description: content)

      json_put(public_files: [{ id: file.public_id, status: }], description: content, files: kept_files)

      expect(file.reload).not_to be_scheduled_for_deletion
      expect(product.reload.description).to include(file.public_id)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ErrorNotifier).not_to have_received(:notify)
    end
  end

  it "refuses array-shaped refund_policy, installment_plan, call_limitation_info and cancellation_discount" do
    json_put(refund_policy: [{ title: "T" }])
    expect(response).to have_http_status(:unprocessable_entity)
    expect(ErrorNotifier).not_to have_received(:notify)

    json_put(installment_plan: [{ number_of_installments: 3 }])
    expect(response).to have_http_status(:unprocessable_entity)
    expect(ErrorNotifier).not_to have_received(:notify)

    json_put(call_limitation_info: [{ maximum_calls_per_day: 3 }])
    expect(response).to have_http_status(:unprocessable_entity)
    expect(ErrorNotifier).not_to have_received(:notify)

    Feature.activate_user(:cancellation_discounts, seller)
    json_put(cancellation_discount: { discount: [] })
    expect(response).to have_http_status(:unprocessable_entity)
    expect(ErrorNotifier).not_to have_received(:notify)
  end

  context "with a membership product" do
    let!(:product) { create(:membership_product, user: seller) }

    it "keeps a tier price when the editor sends nonnumeric cents" do
      tier = product.tiers.first
      price = tier.alive_prices.is_buy.find_by!(recurrence: BasePrice::Recurrence::MONTHLY)
      expect(price.price_cents).to be_positive
      variants = product.tiers.map { |t| { id: t.external_id, name: t.name, rich_content: [] } }
      variants.first[:recurrence_price_values] = { monthly: { enabled: true, price_cents: "x" } }

      expect { json_put(variants:) }.not_to change { price.reload.price_cents }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    [{}, { price_cents: nil }, { price_cents: 250, suggested_price_cents: "x" }].each do |amounts|
      it "rejects invalid tier amounts #{amounts.inspect}" do
        variants = product.tiers.map { |t| { id: t.external_id, name: t.name, rich_content: [] } }
        variants.first[:recurrence_price_values] = { monthly: { enabled: true, **amounts } }

        json_put(variants:)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error_message"]).to include("valid price")
      end
    end

    it "saves the displayed monthly price when the editor prorates a quarterly price" do
      tier = product.tiers.first
      variants = product.tiers.map { |t| { id: t.external_id, name: t.name, rich_content: [] } }
      variants.first[:recurrence_price_values] = { monthly: { enabled: true, price_cents: 1001.0 / 3 } }

      json_put(variants:)

      expect(response).to be_successful
      expect(tier.reload.alive_prices.is_buy.find_by!(recurrence: BasePrice::Recurrence::MONTHLY).price_cents).to eq(334)
    end

    it "refuses to clear a suggested price that another tab changed" do
      Feature.activate_user(:product_editor_stale_content_block, seller)
      tier = product.tiers.first
      tier.save_recurring_prices!("monthly" => { enabled: true, price_cents: 250, suggested_price_cents: 400 })
      snapshot = Product::StaleContentWriteGuard.snapshot_at(tier).as_json
      travel 1.minute
      tier.save_recurring_prices!("monthly" => { enabled: true, price_cents: 250, suggested_price_cents: 500 })
      variants = product.tiers.map { |t| { id: t.external_id, name: t.name, rich_content: [] } }
      variants.first[:updated_at] = snapshot
      variants.first[:recurrence_price_values] = { monthly: { enabled: true, price_cents: 250, suggested_price_cents: nil } }

      json_put(variants:)

      expect(response).to have_http_status(:conflict)
      expect(tier.reload.alive_prices.is_buy.find_by!(recurrence: BasePrice::Recurrence::MONTHLY).suggested_price_cents).to eq(500)
    end

    it "clears the suggested price when the editor sends none" do
      tier = product.tiers.first
      tier.save_recurring_prices!("monthly" => { enabled: true, price_cents: 250, suggested_price_cents: 400 })
      variants = product.tiers.map { |t| { id: t.external_id, name: t.name, rich_content: [] } }
      variants.first[:recurrence_price_values] = { monthly: { enabled: true, price_cents: 250, suggested_price_cents: nil } }

      json_put(variants:)

      expect(response).to be_successful
      expect(tier.reload.alive_prices.is_buy.find_by!(recurrence: BasePrice::Recurrence::MONTHLY)).to have_attributes(price_cents: 250, suggested_price_cents: nil)
    end

    it "keeps the cancellation discount object unchanged when the shape is valid" do
      allow(Product::SaveCancellationDiscountService).to receive(:new).and_call_original
      Feature.activate_user(:cancellation_discounts, seller)

      json_put(
        cancellation_discount: { discount: { type: "percent", percents: "1" }, duration_in_billing_cycles: "3" },
        variants: product.tiers.map { |t| { id: t.external_id, name: t.name, rich_content: [] } },
      )

      expect(response).to be_successful
      expect(Product::SaveCancellationDiscountService).to have_received(:new).with(
        product,
        ActionController::Parameters.new(discount: { type: "percent", percents: "1" }, duration_in_billing_cycles: "3").permit!,
      )
    end
  end

  it "rejects a non-object public file status or variant integration list" do
    json_put(public_files: [{ id: "x", name: "n", status: ["saved"] }])
    expect(ErrorNotifier).not_to have_received(:notify)
    expect(response).to have_http_status(:unprocessable_entity)

    json_put(variants: [{ name: "A", price_difference_cents: 100, integrations: ["discord"], recurrence_price_values: [{ enabled: true }] }])
    expect(ErrorNotifier).not_to have_received(:notify)
    expect(response).to have_http_status(:unprocessable_entity)
  end
end
