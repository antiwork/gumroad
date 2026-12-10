# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:paragraph) { [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Files" }] }] }

  before { sign_in seller }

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

  def page_params(page, **attributes)
    { id: page.external_id, title: page.title, description: { type: "doc", content: page.description }, **attributes }
  end

  describe "POST update with a content page layout" do
    let!(:page) { create(:rich_content, entity: product, title: "Files", description: paragraph) }

    it "saves the grid on a product-level page and serves it back to the editor" do
      post :update, params: editor_save_params(rich_content: [page_params(page, layout: "grid")]), as: :json

      expect(response).to be_successful
      expect(page.reload.layout).to eq("grid")
      expect(product.reload.rich_content_json.sole).to include(id: page.external_id, layout: "grid")
    end

    it "saves the grid on a new page" do
      new_page = { id: "client-page", title: "More files", description: { type: "doc", content: paragraph }, layout: "grid" }

      post :update, params: editor_save_params(rich_content: [page_params(page), new_page]), as: :json

      expect(response).to be_successful
      expect(product.reload.alive_rich_contents.order(:position).map { [_1.title, _1.layout] }).to eq([["Files", "list"], ["More files", "grid"]])
    end

    it "saves the grid on a version-level page" do
      category = create(:variant_category, link: product, title: "Tier")
      tier = create(:variant, variant_category: category, name: "Tier A")
      tier_page = create(:rich_content, entity: tier, title: "Tier files", description: paragraph)
      variants = [{ id: tier.external_id, name: tier.name, price_difference_cents: 0, rich_content: [page_params(tier_page, layout: "grid")] }]

      post :update, params: editor_save_params(variants:, has_same_rich_content_for_all_variants: false, preserved_rich_content_ids: [page.external_id]), as: :json

      expect(response).to be_successful
      expect(tier_page.reload.layout).to eq("grid")
    end

    it "sets a grid page back to the list" do
      page.update!(layout: "grid")

      post :update, params: editor_save_params(rich_content: [page_params(page, layout: "list")]), as: :json

      expect(response).to be_successful
      expect(page.reload.layout).to eq("list")
    end

    it "keeps a grid page a grid when the payload has no layout key" do
      page.update!(layout: "grid")

      post :update, params: editor_save_params(rich_content: [page_params(page, title: "Renamed")]), as: :json

      expect(response).to be_successful
      expect(page.reload).to have_attributes(title: "Renamed", layout: "grid")
    end

    it "does not rewrite a list page that is sent as a list" do
      page.update_columns(updated_at: 1.day.ago)

      expect do
        post :update, params: editor_save_params(rich_content: [page_params(page, layout: "list")]), as: :json
      end.not_to change { page.reload.updated_at }

      expect(response).to be_successful
    end

    it "rejects a layout other than list or grid and saves nothing" do
      post :update, params: editor_save_params(rich_content: [page_params(page, title: "Renamed", layout: "masonry")]), as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to include("Layout must be one of: list, grid")
      expect(page.reload).to have_attributes(title: "Files", layout: "list")
    end
  end
end
