# frozen_string_literal: true

require "spec_helper"

# gumroad-private#6331: a stale editor tab re-sends every page, including pages
# it never edited, and used to write those old copies over newer text.
describe LinksController, type: :controller, versioning: true do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:loaded_at) { Time.zone.local(2026, 12, 12, 19, 32, 3) }
  let(:newer_at) { Time.zone.local(2026, 12, 13, 19, 40, 58) }

  before do
    sign_in seller
    allow(ErrorNotifier).to receive(:notify)
  end

  def doc(text) = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => text }] }]

  def editor_save_params(rich_content: [], variants: [], **overrides)
    {
      id: product.unique_permalink,
      name: product.name,
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      customizable_price: false,
      covers: [],
      files: [],
      has_same_rich_content_for_all_variants: true,
      rich_content:,
      variants:,
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      rich_content_provenance_version: 2,
      **overrides,
    }
  end

  # What the stale tab holds: the page as it was served at `loaded_at`.
  def stale_page_params(page, title: "Intro", text: "Old copy")
    { id: page.external_id, title:, description: { type: "doc", content: doc(text) }, updated_at: loaded_at.iso8601 }
  end

  # The tab loads the page, then another session saves newer text.
  def page_saved_again_elsewhere(entity)
    page = travel_to(loaded_at) { create(:rich_content, entity:, title: "Intro", description: doc("Old copy")) }
    travel_to(newer_at) { page.update!(description: doc("Newer chapter written in another tab")) }
    page
  end

  [[], { type: "doc" }].each do |description|
    it "keeps a newer edit when an older editor resubmits a blank page as #{description.inspect}" do
      page = travel_to(loaded_at) { create(:rich_content, entity: product, title: "Intro", description: []) }
      travel_to(newer_at) { page.update!(description: doc("Newer chapter written in another tab")) }
      submitted = stale_page_params(page).merge(description:)

      post :update, params: editor_save_params(rich_content: [submitted], name: "Another edit"), as: :json

      expect(response).to be_successful
      expect(page.reload.description).to eq(doc("Newer chapter written in another tab"))
      expect(product.reload.name).to eq("Another edit")
    end
  end

  it "keeps the newer text when the stale tab sends the page back unedited" do
    page = page_saved_again_elsewhere(product)

    post :update, params: editor_save_params(rich_content: [stale_page_params(page)]), as: :json

    expect(response).to be_successful
    expect(page.reload).to have_attributes(title: "Intro", description: doc("Newer chapter written in another tab"))
    expect(response.parsed_body["rich_content_updated_at"]).not_to have_key(page.external_id)
    expect(ErrorNotifier).to have_received(:notify).with(
      Product::StaleContentWriteGuard::KEPT_MESSAGE,
      hash_including(product_id: product.id, kept_page_external_ids: [page.external_id])
    )
  end

  it "asks the stale editor to reload the newer content before its next save" do
    page = page_saved_again_elsewhere(product)

    post :update, params: editor_save_params(rich_content: [stale_page_params(page)]), as: :json

    expect(response.parsed_body["kept_newer_content"]).to be(true)
  end

  it "keeps a file embedded by the other tab without keeping unrelated omitted files" do
    page = page_saved_again_elsewhere(product)
    other = create(:product_file, link: product)
    file = create(:product_file, link: product)
    embed = { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }
    page.update!(description: [embed])

    post :update, params: editor_save_params(rich_content: [stale_page_params(page)]), as: :json

    expect(response).to be_successful
    expect(page.reload.embedded_product_file_ids_in_order).to eq([file.id])
    expect(file.reload).to be_alive
    expect(other.reload).to be_deleted
  end

  it "asks for a reload instead of restoring an older page order" do
    page = page_saved_again_elsewhere(product)
    other = create(:rich_content, entity: product, title: "Other", position: 0)
    page.update!(position: 1)

    post :update, params: editor_save_params(rich_content: [stale_page_params(page), { id: other.external_id, title: "Other" }]), as: :json

    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body["error_code"]).to eq("stale_content_conflict")
    expect(page.reload.position).to eq(1)
    expect(other.reload.position).to eq(0)
  end

  context "when the newer page embeds a file" do
    let(:page) { page_saved_again_elsewhere(product) }
    let(:file) { create(:product_file, link: product, display_name: "New name") }

    before do
      page.update!(description: [{ "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }])
    end

    it "rejects a conflicting file edit instead of silently accepting either name" do
      files = [{ id: file.external_id, url: file.url, display_name: "Old name" }]

      post :update, params: editor_save_params(files:, rich_content: [stale_page_params(page)]), as: :json

      expect(response).to have_http_status(:conflict)
      expect(file.reload.display_name).to eq("New name")
    end

    it "accepts unchanged file settings" do
      post :update, params: editor_save_params(files: [file.as_json], rich_content: [stale_page_params(page)]), as: :json

      expect(response).to be_successful
      expect(file.reload.display_name).to eq("New name")
    end

    it "keeps a thumbnail added in another tab when the stale save has no thumbnail to attach" do
      File.open(Rails.root.join("spec/support/fixtures/smilie.png")) do |io|
        file.thumbnail.attach(io:, filename: "smilie.png", content_type: "image/png")
      end
      thumbnail = file.thumbnail.blob
      files = [{ id: file.external_id, url: file.url, thumbnail: nil }]

      post :update, params: editor_save_params(files:, rich_content: [stale_page_params(page)]), as: :json

      expect(response).to have_http_status(:ok)
      expect(file.reload.thumbnail.blob).to eq(thumbnail)
    end

    it "does not reuse the kept file for another upload under the save contract" do
      Feature.activate_user(:product_editor_save_contract, seller)
      files = [{ id: "new-upload", url: file.url, display_name: "Another copy" }]

      post :update, params: editor_save_params(files:, rich_content: [stale_page_params(page)]), as: :json

      expect(response).to be_successful
      expect(file.reload.display_name).to eq("New name")
      expect(product.product_files.alive.pluck(:display_name)).to contain_exactly("Another copy", "New name")
    ensure
      Feature.deactivate_user(:product_editor_save_contract, seller)
    end
  end

  context "when stale edits are blocked" do
    before { Feature.activate_user(:product_editor_stale_content_block, seller) }
    after { Feature.deactivate_user(:product_editor_stale_content_block, seller) }

    it "keeps an untouched page and saves unrelated changes" do
      page = page_saved_again_elsewhere(product)

      post :update, params: editor_save_params(name: "Updated course", rich_content: [stale_page_params(page)]), as: :json

      expect(response).to be_successful
      expect(page.reload.description).to eq(doc("Newer chapter written in another tab"))
      expect(product.reload.name).to eq("Updated course")
    end

    it "rejects a keyed variant with invalid recurrence prices before the stale check" do
      category = create(:variant_category, link: product)
      variant = create(:variant, variant_category: category)
      variants = { "0" => { id: variant.external_id, updated_at: loaded_at.iso8601, recurrence_price_values: [{ enabled: true }] } }

      post :update, params: editor_save_params(variants:), as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to include("Recurrence prices")
      expect(ErrorNotifier).not_to have_received(:notify)
    end

    it "rejects a stale edit submitted as a keyed variant" do
      category = create(:variant_category, link: product)
      variant = travel_to(loaded_at) { create(:variant, variant_category: category, name: "First") }
      travel_to(newer_at) { variant.update!(name: "Newer name") }
      variants = { "0" => { id: variant.external_id, name: "Stale edit", updated_at: loaded_at.iso8601 } }

      post :update, params: editor_save_params(variants:), as: :json

      expect(response).to have_http_status(:conflict)
      expect(variant.reload.name).to eq("Newer name")
    end

    it "rejects a stale edit submitted as a keyed page" do
      page = page_saved_again_elsewhere(product)
      pages = { "0" => stale_page_params(page, text: "Another change") }

      post :update, params: editor_save_params(rich_content: pages), as: :json

      expect(response).to have_http_status(:conflict)
      expect(page.reload.description).to eq(doc("Newer chapter written in another tab"))
    end

    it "still rejects a conflicting edit to the same page" do
      page = page_saved_again_elsewhere(product)

      post :update, params: editor_save_params(rich_content: [stale_page_params(page, text: "Another change")]), as: :json

      expect(response).to have_http_status(:conflict)
      expect(page.reload.description).to eq(doc("Newer chapter written in another tab"))
    end
  end

  it "keeps it again on the stale tab's next save, which still echoes the old time" do
    page = page_saved_again_elsewhere(product)

    2.times { post :update, params: editor_save_params(rich_content: [stale_page_params(page)]), as: :json }

    expect(response).to be_successful
    expect(page.reload.description).to eq(doc("Newer chapter written in another tab"))
  end

  it "writes a page the seller edited in the stale tab, as before" do
    page = page_saved_again_elsewhere(product)

    post :update, params: editor_save_params(rich_content: [stale_page_params(page, text: "Edited in the old tab")]), as: :json

    expect(response).to be_successful
    expect(page.reload.description).to eq(doc("Edited in the old tab"))
    expect(response.parsed_body["rich_content_updated_at"]).to have_key(page.external_id)
    expect(ErrorNotifier).not_to have_received(:notify).with(Product::StaleContentWriteGuard::KEPT_MESSAGE, anything)
  end

  it "writes a title-only edit made in the stale tab" do
    page = page_saved_again_elsewhere(product)

    post :update, params: editor_save_params(rich_content: [stale_page_params(page, title: "Renamed")]), as: :json

    expect(page.reload).to have_attributes(title: "Renamed", description: doc("Old copy"))
  end

  it "writes an older copy sent by a current session: the seller reverted it on purpose" do
    page = page_saved_again_elsewhere(product)

    post :update, params: editor_save_params(rich_content: [stale_page_params(page).merge(updated_at: newer_at.iso8601)]), as: :json

    expect(page.reload.description).to eq(doc("Old copy"))
  end

  it "keeps the newer text of a version-level page" do
    category = create(:variant_category, link: product, title: "Tier")
    tier = create(:variant, variant_category: category, name: "Tier A")
    page = page_saved_again_elsewhere(tier)
    variants = [{ id: tier.external_id, name: tier.name, price_difference_cents: 0, rich_content: [stale_page_params(page)] }]

    post :update, params: editor_save_params(variants:, has_same_rich_content_for_all_variants: false), as: :json

    expect(response).to be_successful
    expect(page.reload.description).to eq(doc("Newer chapter written in another tab"))
  end

  it "writes the page when its history can't show what the tab was given" do
    page = page_saved_again_elsewhere(product)
    page.versions.delete_all

    post :update, params: editor_save_params(rich_content: [stale_page_params(page)]), as: :json

    expect(page.reload.description).to eq(doc("Old copy"))
  end
end
