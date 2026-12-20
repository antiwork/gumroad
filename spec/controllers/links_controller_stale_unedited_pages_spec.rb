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
