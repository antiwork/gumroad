# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe LibraryController, :vcr, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:user) { create(:user) }
  let(:policy_klass) { PurchasePolicy }

  before do
    sign_in user
  end

  describe "GET download_files" do
    let!(:purchase) { create(:purchase, purchaser: user, link: create(:product_with_pdf_file)) }

    before { purchase.create_url_redirect! }

    context "with the feature off" do
      it "is not found, and the Library offers no selection" do
        expect { get :download_files, params: { purchase_ids: purchase.external_id } }.to raise_error(ActionController::RoutingError)

        get :index
        expect(inertia.props[:bulk_download]).to be_nil
      end
    end

    context "with the feature on" do
      before { Feature.activate_user(:library_bulk_download, user) }

      it_behaves_like "authorize called for action", :get, :download_files do
        let(:record) { Purchase }
        let(:policy_method) { :index? }
      end

      it "offers selection and returns the download page's own file links" do
        get :index
        expect(inertia.props[:bulk_download]).to eq(max_purchases: 100)

        get :download_files, params: { purchase_ids: purchase.external_id }

        file = purchase.url_redirect.alive_product_files.first
        expect(response.parsed_body).to eq(
          "files" => [{ "url" => url_redirect_download_product_files_path(purchase.url_redirect.token, product_file_ids: [file.external_id]) }],
          "skipped" => []
        )
      end

      it "ignores another buyer's purchase" do
        other = create(:purchase, link: create(:product_with_pdf_file))
        other.create_url_redirect!

        get :download_files, params: { purchase_ids: other.external_id }

        expect(response.parsed_body).to eq("files" => [], "skipped" => [])
      end
    end
  end

  describe "GET index" do
    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { Purchase }
    end

    it "offers the action that opens a product's files only to a buyer with the feature" do
      get :index
      expect(inertia.props[:open_files_action]).to be(false)

      Feature.activate_user(:library_open_files, user)
      get :index
      expect(inertia.props[:open_files_action]).to be(true)
    end

    describe "transfers" do
      it "hides transfers while the feature is off" do
        get :index
        expect(inertia.props).to include(can_transfer: false, pending_transfer: nil)
      end

      it "shows the transfer that is waiting to be accepted" do
        Feature.activate_user(LibraryTransfer::FEATURE, user)
        purchase = create(:purchase, purchaser: user)
        LibraryTransfer.create!(sender: user, to_email: "new@example.com", purchase:)

        get :index

        expect(inertia.props).to include(can_transfer: true, pending_transfer: { to_email: "new@example.com", product_name: purchase.link.name })
      end
    end

    describe "normal products" do
      let!(:visible_purchase) { create(:purchase, purchaser: user, link: create(:product, name: "Visible Product")) }

      it "renders Library/Index with Inertia" do
        get :index
        expect(response).to be_successful
        expect(inertia.component).to eq("Library/Index")
        expect(inertia.props[:results]).to be_an(Array)
        expect(inertia.props[:results].map { |r| r.dig(:product, :name) }).to include("Visible Product")
        expect(inertia.props[:pagination]).to eq(page: 1, pages: 1, from: 1, to: 1, count: 1)
        expect(inertia.props[:archived_count]).to eq(0)
        expect(inertia.props[:unarchived_count]).to eq(1)
        expect(inertia.props[:receipt_purchases]).to eq([])
      end

      it "passes the filter params through to the presenter and echoes them back" do
        get :index, params: { sort: "purchase_date", query: "Visible", creators: "abc,def", bundles: "ghi", show_archived_only: "true", subscriptions_only: "true", page: "1" }

        expect(inertia.props[:search]).to eq(
          sort: "purchase_date",
          query: "Visible",
          creators: ["abc", "def"],
          bundles: [],
          show_archived_only: false,
          subscriptions_only: true
        )
      end

      it "forwards the bundles param on the Purchases tab" do
        get :index, params: { sort: "purchase_date", query: "Visible", creators: "abc,def", bundles: "ghi", show_archived_only: "true", page: "1" }

        expect(inertia.props[:search]).to eq(
          sort: "purchase_date",
          query: "Visible",
          creators: ["abc", "def"],
          bundles: ["ghi"],
          show_archived_only: true,
          subscriptions_only: false
        )
      end

      it "ignores array- and hash-shaped page and query params instead of erroring" do
        get :index, params: { page: ["2"], query: { a: "b" } }

        expect(response).to be_successful
        expect(inertia.props[:pagination][:page]).to eq(1)
        expect(inertia.props[:search][:query]).to eq("")
      end

      it "serves the requested page of results" do
        create_list(:purchase, 15, purchaser: user)

        get :index, params: { page: "2" }

        expect(inertia.props[:pagination]).to eq(page: 2, pages: 2, from: 16, to: 16, count: 16)
        expect(inertia.props[:results].size).to eq(1)
      end

      it "doesn't show refunded purchases" do
        refunded_purchase = create(:purchase, purchaser: user, link: create(:product, name: "Refunded Product"))
        refunded_purchase.update_column(:stripe_refunded, true)
        get :index
        expect(response).to be_successful
        product_names = inertia.props[:results].map { |r| r.dig(:product, :name) }
        expect(product_names).to include("Visible Product")
        expect(product_names).to_not include("Refunded Product")
      end

      it "doesn't show charged back purchases" do
        chargeback_purchase = create(:purchase, purchaser: user, link: create(:product, name: "Chargeback Product"))
        chargeback_purchase.update_column(:chargeback_date, Time.current)
        get :index
        expect(response).to be_successful
        product_names = inertia.props[:results].map { |r| r.dig(:product, :name) }
        expect(product_names).to include("Visible Product")
        expect(product_names).to_not include("Chargeback Product")
      end

      it "doesn't show gift sender purchases" do
        link = create(:product, name: "Product name")
        purchase = create(:purchase, purchaser: user, link:, is_gift_sender_purchase: true)
        create(:gift, gifter_email: "sahil@gumroad.com", giftee_email: "sahil2@gumroad.com", link_id: link.id, gifter_purchase_id: purchase.id)
        get :index
        expect(response).to be_successful
        product_names = inertia.props[:results].map { |r| r.dig(:product, :name) }
        expect(product_names).to_not include(link.name)
      end
    end

    describe "failed webhooks" do
      before do
        @purchase = create(:purchase, url_redirect: nil, webhook_failed: true, purchaser: user)
      end

      it "renders successfully" do
        get :index
        expect(response).to be_successful
        expect(inertia.component).to eq("Library/Index")
      end
    end

    describe "purchase_analytics prop" do
      it "is empty when no purchase_id params are present" do
        get :index
        expect(inertia.props[:purchase_analytics]).to eq({})
      end

      it "includes analytics for the buyer's purchases whose seller has a pixel" do
        seller = create(:user, facebook_pixel_id: "1234567890")
        purchase = create(:free_purchase, purchaser: user, link: create(:product, user: seller))

        get :index, params: { purchase_id: [purchase.external_id] }

        analytics = inertia.props[:purchase_analytics]
        expect(analytics.keys.map(&:to_s)).to include(purchase.external_id)
        expect(analytics.values.first[:analytics][:facebook_pixel_id]).to eq("1234567890")
        expect(analytics.values.first[:purchase_event][:purchase_external_id]).to eq(purchase.external_id)
      end

      it "includes analytics when a single purchase_id is given (bundle redirect)" do
        seller = create(:user, facebook_pixel_id: "1234567890")
        purchase = create(:free_purchase, purchaser: user, link: create(:product, user: seller))

        get :index, params: { purchase_id: purchase.external_id }

        analytics = inertia.props[:purchase_analytics]
        expect(analytics.keys.map(&:to_s)).to include(purchase.external_id)
        expect(analytics.values.first[:analytics][:facebook_pixel_id]).to eq("1234567890")
      end

      it "shows the receipt without seller analytics when the product has no creator" do
        purchase = create(:free_purchase, purchaser: user)
        purchase.link.update_column(:user_id, nil)

        get :index, params: { purchase_id: purchase.external_id }

        expect(inertia.props[:receipt_purchases]).to contain_exactly(include(id: purchase.external_id))
        expect(inertia.props[:purchase_analytics]).to eq({})
      end

      it "excludes purchases whose seller has no third-party analytics configured" do
        purchase = create(:free_purchase, purchaser: user, link: create(:product))

        get :index, params: { purchase_id: [purchase.external_id] }

        expect(inertia.props[:purchase_analytics]).to eq({})
      end

      it "does not expose analytics for purchases that don't belong to the buyer" do
        seller = create(:user, facebook_pixel_id: "1234567890")
        other_purchase = create(:free_purchase, link: create(:product, user: seller))

        get :index, params: { purchase_id: [other_purchase.external_id] }

        expect(inertia.props[:purchase_analytics]).to eq({})
      end
    end

    describe "receipt_purchases prop" do
      it "returns the receipt data for the buyer's purchases named in purchase_id params" do
        purchase = create(:free_purchase, purchaser: user, link: create(:product))

        get :index, params: { purchase_id: [purchase.external_id] }

        expect(inertia.props[:receipt_purchases]).to eq([
                                                          {
                                                            id: purchase.external_id,
                                                            email: purchase.email,
                                                            free: true,
                                                            seller_id: purchase.seller.external_id,
                                                            seller_name: purchase.seller.name_or_username,
                                                            permalink: purchase.link.unique_permalink,
                                                            has_third_party_analytics: false,
                                                          }
                                                        ])
      end

      it "does not expose purchases that don't belong to the buyer" do
        other_purchase = create(:free_purchase, link: create(:product))

        get :index, params: { purchase_id: [other_purchase.external_id] }

        expect(inertia.props[:receipt_purchases]).to eq([])
      end
    end

    context "when an unconfirmed user attempts to access the library" do
      shared_examples "sends confirmation instructions" do
        it "disallows access and sends confirmation instructions" do
          allow(controller).to receive(:current_user).and_return(user)
          expect(user).to receive(:resend_confirmation_instructions)

          get :index

          expect(response).to redirect_to settings_main_path
          expect(flash[:warning]).to eq("Please check your email to confirm your address before you can see that.")
        end
      end

      before do
        user.update_attribute(:confirmed_at, nil)
      end

      context "when no confirmation instructions were sent to user" do
        before do
          user.update_attribute(:confirmation_sent_at, nil)
        end

        it_behaves_like "sends confirmation instructions"
      end

      context "when previous confirmation instructions were sent more than 24 hours ago" do
        before do
          user.update_attribute(:confirmation_sent_at, 25.hours.ago)
        end

        it_behaves_like "sends confirmation instructions"
      end

      context "when confirmation instructions were sent within the last 24 hours" do
        before do
          user.update_attribute(:confirmation_sent_at, 5.hours.ago)
        end

        it "doesn't send duplicate confirmation instructions" do
          allow(controller).to receive(:current_user).and_return(user)
          expect(user).not_to receive(:resend_confirmation_instructions)

          get :index
        end
      end

      context "when the page is refreshed while the queued resend hasn't run yet" do
        before do
          user.update_attribute(:confirmation_sent_at, nil)
        end

        it "enqueues exactly one resend, because confirmation_sent_at is stamped at enqueue time" do
          allow(controller).to receive(:current_user).and_return(user)

          expect do
            get :index
            get :index
          end.to change { ResendConfirmationEmailJob.jobs.size }.by(1)
        end
      end
    end

    describe "suspended (tos) user" do
      before do
        @admin_user = create(:user)
        @product = create(:product, user:)
        user.flag_for_tos_violation(author_id: @admin_user.id, product_id: @product.id)
        user.suspend_for_tos_violation(author_id: @admin_user.id)
        # NOTE: The invalidate_active_sessions! callback from suspending the user, interferes
        # with the login mechanism, this is a hack get the `sign_in user` method work correctly
        request.env["warden"].session["last_sign_in_at"] = DateTime.current.to_i
      end

      it "allows access" do
        get :index
        expect(response).to be_successful
      end
    end

    describe "suspended (fraud) user" do
      before do
        @admin_user = create(:user)
        user.flag_for_fraud(author_id: @admin_user.id)
        user.suspend_for_fraud(author_id: @admin_user.id)
      end

      it "disallows access and redirects to the login page" do
        get :index
        expect(response).to redirect_to "/login"
      end
    end
  end

  describe "PATCH archive" do
    let!(:purchase) { create(:purchase, purchaser: user) }

    it_behaves_like "authorize called for action", :patch, :archive do
      let(:record) { purchase }
      let(:request_params) { { id: purchase.external_id } }
    end

    it "archives the purchase" do
      expect do
        patch :archive, params: { id: purchase.external_id }

        expect(response).to redirect_to(library_path)
        expect(flash[:notice]).to eq("Product archived!")
      end.to change { purchase.reload.is_archived }.from(false).to(true)
    end
  end

  describe "PATCH unarchive" do
    let!(:purchase) { create(:purchase, purchaser: user, is_archived: true) }

    it_behaves_like "authorize called for action", :patch, :unarchive do
      let(:record) { purchase }
      let(:request_params) { { id: purchase.external_id } }
    end

    it "unarchives the purchase" do
      expect do
        patch :unarchive, params: { id: purchase.external_id }

        expect(response).to redirect_to(library_path)
        expect(flash[:notice]).to eq("Product unarchived!")
      end.to change { purchase.reload.is_archived }.from(true).to(false)
    end
  end

  describe "PATCH delete" do
    let!(:purchase) { create(:purchase, purchaser: user) }

    it_behaves_like "authorize called for action", :patch, :delete do
      let(:record) { purchase }
      let(:request_params) { { id: purchase.external_id } }
    end

    it "hides the purchase from the library without deleting the row" do
      expect do
        patch :delete, params: { id: purchase.external_id }

        expect(response).to redirect_to(library_path)
        expect(flash[:notice]).to eq("Removed from your library!")
      end.to change { purchase.reload.is_deleted_by_buyer }.from(false).to(true)

      # The copy promises the buyer keeps access and support can restore the card, so removal must
      # stay a reversible flag flip (gumroad-private#1762).
      expect(Purchase.exists?(purchase.id)).to be(true)
      expect(purchase.reload.purchase_state).to eq("successful")
      purchase.update!(is_deleted_by_buyer: false)
      expect(user.purchases.visible_in_library).to include(purchase)
    end
  end
end
