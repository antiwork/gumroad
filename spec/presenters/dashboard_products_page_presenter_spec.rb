# frozen_string_literal: true

require "spec_helper"

describe DashboardProductsPagePresenter do
  let(:seller) { create(:user) }
  let(:pundit_user) { SellerContext.new(user: seller, seller:) }
  let(:presenter) { described_class.new(pundit_user:) }
  let(:start) { 1.hour.ago }

  def row_for(product)
    presenter.products_table_props[:products].find { _1["id"] == product.id }
  end

  describe "#products_table_props" do
    it "carries the play sessions and their average length for a product with a build" do
      product = create(:product, user: seller)
      build = create(:product_build, :live, product:)
      purchase = create(:purchase, link: product)
      long = ProductBuildPlaySession.start!(product_build: build, purchase:, at: start)
      long.update!(last_heartbeat_at: start + 6.minutes)
      short = ProductBuildPlaySession.start!(product_build: build, purchase:, at: start)
      short.update!(last_heartbeat_at: start + 2.minutes)

      expect(row_for(product)).to include("play_sessions_count" => 2, "average_play_session_seconds" => 4.minutes.to_i)
    end

    it "counts none for a product with a build nobody played" do
      product = create(:product, user: seller)
      create(:product_build, :live, product:)

      expect(row_for(product)).to include("play_sessions_count" => 0, "average_play_session_seconds" => nil)
    end

    it "leaves the keys off a product with no build" do
      product = create(:product, user: seller)

      expect(row_for(product)).not_to include("play_sessions_count", "average_play_session_seconds")
    end

    it "counts only the plays of the product's own builds" do
      product = create(:product, user: seller)
      create(:product_build, :live, product:)
      other_product = create(:product, user: seller)
      other_build = create(:product_build, :live, product: other_product)
      ProductBuildPlaySession.start!(product_build: other_build, purchase: create(:purchase, link: other_product), at: start)

      expect(row_for(product)).to include("play_sessions_count" => 0)
      expect(row_for(other_product)).to include("play_sessions_count" => 1)
    end
  end

  describe "tags" do
    let!(:tagged) { create(:product, user: seller).tap { |product| %w[icons fonts].each { product.tag!(_1) } } }
    let!(:untagged) { create(:product, user: seller) }
    let!(:membership) { create(:membership_product, user: seller).tap { _1.tag!("community") } }

    def membership_row
      presenter.memberships_table_props[:memberships].find { _1["id"] == membership.id }
    end

    it "lists each row's tags when the flag is on" do
      Feature.activate_user(:products_dashboard_tags, seller)

      expect(row_for(tagged)["tags"]).to contain_exactly("icons", "fonts")
      expect(row_for(untagged)["tags"]).to eq([])
      expect(membership_row["tags"]).to eq(["community"])
    end

    it "loads the tags once for the page, not once per row" do
      Feature.activate_user(:products_dashboard_tags, seller)
      create_list(:product, 2, user: seller).each { _1.tag!("audio") }
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].match?(/FROM `(tags|product_taggings)`/) }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { presenter.products_table_props }

      expect(queries.size).to eq(2)
    end

    it "leaves the key off when the flag is off" do
      expect(row_for(tagged)).not_to include("tags")
      expect(membership_row).not_to include("tags")
    end
  end

  describe "status filter" do
    let!(:published) { create(:product, user: seller) }
    let!(:preorder) { create(:product, user: seller, is_in_preorder_state: true) }
    let!(:draft) { create(:product, user: seller, draft: true) }
    let!(:disabled) { create(:product, user: seller, purchase_disabled_at: Time.current) }
    let!(:published_membership) { create(:membership_product, user: seller) }
    let!(:unpublished_membership) { create(:membership_product, user: seller, purchase_disabled_at: Time.current) }

    def presenter_for(status)
      described_class.new(pundit_user:, status:)
    end

    def product_ids(status)
      presenter_for(status).products_table_props[:products].map { _1["id"] }
    end

    def membership_ids(status)
      presenter_for(status).memberships_table_props[:memberships].map { _1["id"] }
    end

    context "with the flag on" do
      before { Feature.activate_user(:products_status_filter, seller) }

      it "lists published products and memberships, pre-orders included" do
        expect(product_ids("published")).to contain_exactly(published.id, preorder.id)
        expect(membership_ids("published")).to contain_exactly(published_membership.id)
      end

      it "lists drafts and disabled listings as unpublished" do
        expect(product_ids("unpublished")).to contain_exactly(draft.id, disabled.id)
        expect(membership_ids("unpublished")).to contain_exactly(unpublished_membership.id)
      end

      it "stays empty when nothing matches and the list is sorted by price" do
        Link.where(id: [draft.id, disabled.id]).update_all(draft: false, purchase_disabled_at: nil)
        index_model_records(Link)

        presenter = described_class.new(
          pundit_user:, status: "unpublished", products_sort: { key: "display_price_cents", direction: "asc" }
        )

        expect(presenter.products_table_props[:products]).to be_empty
      end

      it "ignores a value it does not know" do
        expect(product_ids("sold")).to contain_exactly(published.id, preorder.id, draft.id, disabled.id)
        expect(presenter_for("sold").page_props).to include(status_filter_enabled: true, status: nil)
      end
    end

    it "does not filter or offer the menu with the flag off" do
      expect(product_ids("unpublished")).to contain_exactly(published.id, preorder.id, draft.id, disabled.id)
      expect(presenter_for("unpublished").page_props).to include(status_filter_enabled: false, status: nil)
    end
  end
end
