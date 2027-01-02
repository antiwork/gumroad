# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Settings::ProfileController, :vcr, type: :controller, inertia: true do
  let(:seller) { create(:named_seller) }
  let(:pundit_user) { SellerContext.new(user: user_with_role_for_seller, seller:) }

  include_context "with user signed in as admin for seller"

  it_behaves_like "authorize called for controller", Settings::ProfilePolicy do
    let(:record) { :profile }
  end

  describe "GET show" do
    it "returns successful response with Inertia page data" do
      get :show

      expect(response).to be_successful
      expect(inertia.component).to eq("Settings/Profile/Show")
      profile_presenter = ProfilePresenter.new(pundit_user: controller.pundit_user, seller:)
      expected_props = profile_presenter.profile_settings_props(request:)
      # Compare only the expected props from inertia.props (ignore shared props)
      actual_props = inertia.props.slice(*expected_props.keys)
      expect(actual_props).to eq(expected_props)
    end

    it "includes read-only preview props and owner-only editable profile props" do
      product = create(:product, user: seller)
      section = create(:seller_profile_products_section, seller:, shown_products: [product.id])
      seller.seller_profile.update!(json_data: { tabs: [{ name: "", sections: [section.id] }] })

      get :show

      expect(inertia.props[:creator_profile][:can_edit]).to eq(false)
      expect(inertia.props).not_to have_key(:products)
      expect(inertia.props[:sections].sole).not_to have_key(:shown_products)

      expect(inertia.props[:editable_profile][:creator_profile][:can_edit]).to eq(true)
      expect(inertia.props[:editable_profile][:products]).to include({ id: product.external_id, name: product.name })
      expect(inertia.props[:editable_profile][:sections].sole).to include(
        header: section.header || "",
        hide_header: section.hide_header?,
        shown_products: [product.external_id],
      )
    end
  end

  describe "PUT update" do
    before do
      sign_in seller
      request.headers["X-Inertia"] = "true"
    end

    it "submits the form successfully" do
      put :update, params: { user: { name: "New name" } }
      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Changes saved!")
      expect(seller.reload.name).to eq("New name")
    end

    it "hides the public profile subscribe form when asked" do
      expect(seller.hide_follow_form?).to be(false)

      put :update, params: { user: { hide_follow_form: true } }

      expect(response).to redirect_to(profile_path)
      expect(seller.reload.hide_follow_form?).to be(true)
    end

    it "hides the wishlist button when asked" do
      Feature.activate_user(:wishlist_button_setting, seller)

      put :update, params: { user: { hide_wishlist_button: true } }

      expect(seller.reload.hide_wishlist_button).to be(true)
    end

    it "ignores the wishlist button setting while the feature is off" do
      put :update, params: { user: { name: "New name", hide_wishlist_button: true } }

      expect(seller.reload).to have_attributes(name: "New name", hide_wishlist_button: false)
    end

    describe "the page for new subscribers" do
      before do
        seller.update!(user_risk_state: "compliant")
        Feature.activate_user(:follow_redirect_url, seller)
      end

      it "saves and clears the URL" do
        put :update, params: { user: { follow_redirect_url: "example.com/welcome" } }
        expect(seller.reload.follow_redirect_url).to eq("https://example.com/welcome")

        put :update, params: { user: { follow_redirect_url: "" } }
        expect(seller.reload.follow_redirect_url).to be_nil
      end

      it "refuses a URL that is not a web page" do
        put :update, params: { user: { name: "New name", follow_redirect_url: "javascript:alert(1)" } }

        expect(seller.reload.follow_redirect_url).to be_nil
        expect(seller.name).not_to eq("New name")
      end

      it "names the field in the JSON answer only when nothing else was refused" do
        request.env.delete("HTTP_X_INERTIA")

        put :update, params: { user: { follow_redirect_url: "javascript:alert(1)" } }, as: :json
        expect(response.parsed_body).to include("success" => false, "error_field" => "follow_redirect_url")

        put :update, params: { user: { name: "a" * 101, follow_redirect_url: "javascript:alert(1)" } }, as: :json
        expect(response.parsed_body).to include("success" => false)
        expect(response.parsed_body).not_to have_key("error_field")
      end

      it "ignores the URL while the feature is off" do
        Feature.deactivate_user(:follow_redirect_url, seller)

        put :update, params: { user: { name: "New name", follow_redirect_url: "https://example.com" } }

        expect(seller.reload).to have_attributes(name: "New name", follow_redirect_url: nil)
      end

      it "ignores the URL until the account is reviewed" do
        seller.update!(user_risk_state: "not_reviewed")

        put :update, params: { user: { name: "New name", follow_redirect_url: "https://example.com" } }

        expect(seller.reload).to have_attributes(name: "New name", follow_redirect_url: nil)
      end
    end

    it "updates the profile design fields" do
      seller.seller_profile.update!(background_color: "#ffffff", highlight_color: "#ff90e8", font: "ABC Favorit")

      put :update, params: { seller_profile: { background_color: "#000000", highlight_color: "#009a49", font: "Roboto Mono" } }

      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Changes saved!")
      expect(seller.reload.seller_profile).to have_attributes(
        background_color: "#000000",
        highlight_color: "#009a49",
        font: "Roboto Mono",
      )
    end

    it "updates the corner radius and button hover" do
      put :update, params: { seller_profile: { border_radius: "large", button_hover: "none" } }

      expect(response).to redirect_to(profile_path)
      expect(seller.reload.seller_profile).to have_attributes(border_radius: "large", button_hover: "none")
    end

    it "rejects a corner radius or button hover outside the allowed choices" do
      put :update, params: { seller_profile: { border_radius: "huge", button_hover: "bounce" } }

      expect(response).to redirect_to(profile_path)
      expect(flash[:alert]).to eq("Border radius is not included in the list and Button hover is not included in the list")
      expect(seller.reload.seller_profile).to have_attributes(border_radius: "small", button_hover: "lift")
    end

    it "leaves the other design fields alone when only one is sent" do
      seller.seller_profile.update!(background_color: "#ffffff", highlight_color: "#ff90e8", font: "ABC Favorit")

      put :update, params: { seller_profile: { font: "Domine" } }

      expect(seller.reload.seller_profile).to have_attributes(
        font: "Domine",
        background_color: "#ffffff",
        highlight_color: "#ff90e8",
      )
    end

    it "rejects a font outside the allowed choices" do
      seller.seller_profile.update!(font: "ABC Favorit")

      put :update, params: { seller_profile: { font: "Comic Sans" } }

      expect(seller.reload.seller_profile.font).to eq("ABC Favorit")
    end

    it "rejects a colour that is not a hex value" do
      seller.seller_profile.update!(highlight_color: "#ff90e8")

      put :update, params: { seller_profile: { highlight_color: "not-a-colour" } }

      expect(seller.reload.seller_profile.highlight_color).to eq("#ff90e8")
    end

    it "rejects a non-string colour without raising an exception" do
      seller.seller_profile.update!(background_color: "#ffffff")

      put :update, params: { seller_profile: { background_color: 1 } }

      expect(response).to redirect_to(profile_path)
      expect(flash[:alert]).to eq("Background color is not a valid hexadecimal color")
      expect(seller.reload.seller_profile.background_color).to eq("#ffffff")
    end

    describe "when the user has not confirmed their email address" do
      before do
        seller.update!(confirmed_at: nil)
      end

      it "returns an error" do
        put :update, params: { user: { name: "New name" } }
        expect(response).to redirect_to(profile_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("You have to confirm your email address before you can do that.")
      end
    end

    describe "custom_html (clear-only from this surface)" do
      it "clears a live custom profile page when sent a blank value" do
        seller.update!(custom_html: "<h1>Custom</h1>")
        expect(seller.reload.has_custom_landing_page?).to be(true)

        put :update, params: { user: { custom_html: "" } }

        expect(response).to redirect_to(profile_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Changes saved!")
        expect(seller.reload.has_custom_landing_page?).to be(false)
      end

      it "rejects a non-blank custom_html so it can't bypass the sanitized API" do
        put :update, params: { user: { custom_html: "<script>alert(1)</script>" } }

        expect(response).to redirect_to(profile_path)
        expect(flash[:alert]).to eq("Custom HTML can only be edited through the Gumroad CLI or API.")
        expect(seller.reload.has_custom_landing_page?).to be(false)
      end

      it "does not clobber an existing page when another field is saved without custom_html" do
        seller.update!(custom_html: "<h1>Custom</h1>")

        put :update, params: { user: { name: "New name" } }

        expect(response).to have_http_status :see_other
        expect(seller.reload.name).to eq("New name")
        expect(seller.has_custom_landing_page?).to be(true)
      end
    end

    describe "banner_blob_id" do
      def upload(name = "test.png")
        ActiveStorage::Blob.create_and_upload!(io: file_fixture("test.png").open, filename: name, content_type: "image/png")
      end

      context "when banners are enabled for the seller" do
        before { Feature.activate_user(:profile_banner, seller) }

        it "attaches the uploaded banner" do
          blob = upload

          put :update, params: { banner_blob_id: blob.signed_id }, as: :json

          expect(response).to redirect_to(profile_path)
          expect(flash[:notice]).to eq("Changes saved!")
          expect(seller.seller_profile.reload.banner.blob).to eq(blob)
        end

        it "removes the banner when sent a blank value" do
          seller.seller_profile.update!(banner: upload)

          put :update, params: { banner_blob_id: nil }, as: :json

          expect(flash[:notice]).to eq("Changes saved!")
          expect(seller.seller_profile.reload.banner).not_to be_attached
        end

        it "leaves the banner alone when it is not sent" do
          blob = upload
          seller.seller_profile.update!(banner: blob)

          put :update, params: { seller_profile: { font: "Inter" } }, as: :json

          expect(seller.seller_profile.reload.banner.blob).to eq(blob)
        end

        it "keeps the current banner when another field is refused" do
          blob = upload
          seller.seller_profile.update!(banner: blob)

          put :update, params: { banner_blob_id: upload("new.png").signed_id, seller_profile: { font: "Comic Sans" } }, as: :json

          expect(flash[:alert]).to be_present
          expect(seller.seller_profile.reload.banner.blob).to eq(blob)
        end

        it "refuses a signed id it cannot read" do
          put :update, params: { banner_blob_id: "tampered", user: { name: "New name" } }, as: :json

          expect(flash[:alert]).to eq("The banner could not be found. Please upload it again.")
          expect(seller.reload.name).not_to eq("New name")
        end

        it "refuses a blob whose file never finished uploading" do
          blob = ActiveStorage::Blob.create_before_direct_upload!(filename: "x.png", byte_size: 10, checksum: Digest::MD5.base64digest("x"), content_type: "image/png")

          put :update, params: { banner_blob_id: blob.signed_id }, as: :json

          expect(flash[:alert]).to eq("The banner could not be found. Please upload it again.")
          expect(User.find(seller.id).seller_profile.banner).not_to be_attached
        end
      end

      it "refuses a banner while banners are off for the seller" do
        put :update, params: { banner_blob_id: upload.signed_id }, as: :json

        expect(flash[:alert]).to eq("Banners are not available for your profile.")
        expect(User.find(seller.id).seller_profile.banner).not_to be_attached
      end
    end

    describe "profile_layout" do
      it "saves the layout and leaves the pages and sections alone" do
        Feature.activate_user(:profile_layouts, seller)
        section = create(:seller_profile_products_section, seller:)
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Books", sections: [section.id] }] })

        expect do
          put :update, params: { seller_profile: { profile_layout: "sidebar" } }, as: :json
        end.not_to change { [seller.seller_profile.reload.json_data, seller.seller_profile_sections.pluck(:id, :json_data)] }

        expect(flash[:notice]).to eq("Changes saved!")
        expect(seller.seller_profile.reload.profile_layout).to eq("sidebar")
      end

      it "refuses a layout that does not exist" do
        Feature.activate_user(:profile_layouts, seller)

        put :update, params: { seller_profile: { profile_layout: "masonry" } }, as: :json

        expect(flash[:alert]).to be_present
        expect(User.find(seller.id).seller_profile.profile_layout).to eq("classic")
      end

      it "refuses a layout while layouts are off for the seller" do
        put :update, params: { seller_profile: { profile_layout: "sidebar" } }, as: :json

        expect(flash[:alert]).to eq("Layouts are not available for your profile.")
        expect(User.find(seller.id).seller_profile.profile_layout).to eq("classic")
      end
    end

    it "saves tabs and cleans up orphan sections" do
      section1 = create(:seller_profile_products_section, seller:)
      section2 = create(:seller_profile_posts_section, seller:)
      create(:seller_profile_posts_section, seller:)
      create(:seller_profile_posts_section, seller:, product: create(:product))
      seller.avatar.attach(file_fixture("test.png"))

      put :update, params: { tabs: [{ name: "Tab 1", sections: [section1.external_id] }, { name: "Tab 2", sections: [section2.external_id] }, { name: "Tab 3", sections: [] }] }
      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Changes saved!")
      expect(seller.seller_profile_sections.count).to eq 3
      expect(seller.seller_profile_sections.on_profile.count).to eq 2
      expect(seller.reload.seller_profile.json_data["tabs"]).to eq [{ name: "Tab 1", sections: [section1.id] }, { name: "Tab 2", sections: [section2.id] }, { name: "Tab 3", sections: [] }].as_json
      expect(seller.avatar.attached?).to be(true) # Ensure the avatar remains attached
    end

    describe "batch-saving sections" do
      let(:temp_id) { "0b8f3782-3a85-4f93-8e3c-2b1f5d3e8a90" }

      it "creates sections carrying temporary ids and maps tab references to the new records" do
        expect do
          put :update, params: {
            sections: [{ id: temp_id, type: "SellerProfileSubscribeSection", header: "Subscribe", hide_header: false, button_label: "Follow" }],
            tabs: [{ name: "Tab 1", sections: [temp_id] }],
          }, as: :json
        end.to change { seller.seller_profile_sections.count }.from(0).to(1)

        expect(response).to redirect_to(profile_path)
        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Changes saved!")
        section = seller.seller_profile_subscribe_sections.sole
        expect(section).to have_attributes(header: "Subscribe", hide_header: false, button_label: "Follow")
        expect(seller.reload.seller_profile.json_data["tabs"]).to eq [{ name: "Tab 1", sections: [section.id] }].as_json
      end

      it "updates existing sections and creates new ones in the same save" do
        products = create_list(:product, 2, user: seller)
        existing = create(:seller_profile_products_section, seller:, header: "Old")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [existing.id] }] })

        put :update, params: {
          sections: [
            { id: existing.external_id, header: "Updated", shown_products: products.map(&:external_id) },
            { id: temp_id, type: "SellerProfileProductsSection", header: "New", shown_products: [], default_product_sort: "page_layout", show_filters: false, add_new_products: true },
          ],
          tabs: [{ name: "Tab 1", sections: [existing.external_id, temp_id] }],
          profile_version: seller.seller_profile.layout_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(seller.seller_profile_sections.count).to eq 2
        expect(existing.reload).to have_attributes(header: "Updated", hide_header: false, shown_products: products.map(&:id))
        new_section = seller.seller_profile_sections.where.not(id: existing.id).sole
        expect(new_section.header).to eq("New")
        expect(seller.reload.seller_profile.json_data["tabs"]).to eq [{ name: "Tab 1", sections: [existing.id, new_section.id] }].as_json
      end

      it "updates shown_posts, add_new_posts and layout on an existing posts section" do
        post1 = create(:published_installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true)
        post2 = create(:published_installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true)
        existing = create(:seller_profile_posts_section, seller:, header: "Old", shown_posts: [post1.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [existing.id] }] })

        put :update, params: {
          sections: [{ id: existing.external_id, header: "Updated", shown_posts: [post1.external_id, post2.external_id], add_new_posts: true, layout: "grid" }],
          tabs: [{ name: "Tab 1", sections: [existing.external_id] }],
          profile_version: seller.seller_profile.layout_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(existing.reload).to have_attributes(header: "Updated", shown_posts: [post1.id, post2.id], add_new_posts: true, layout: "grid")
      end

      it "keeps a post published after the editor loaded and removes only the displayed posts the seller unticked" do
        shown = create(:published_installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true)
        unticked = create(:published_installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true)
        scheduled = create(:installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true, published_at: nil)
        existing = create(:seller_profile_posts_section, seller:, shown_posts: [shown.id, unticked.id, scheduled.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [existing.id] }] })
        scheduled.update!(published_at: Time.current)

        put :update, params: {
          sections: [{ id: existing.external_id, shown_posts: [shown.external_id], displayed_posts: [shown.external_id, unticked.external_id] }],
          tabs: [{ name: "Tab 1", sections: [existing.external_id] }],
          profile_version: seller.seller_profile.layout_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(existing.reload.shown_posts).to eq([shown.id, scheduled.id])
      end

      it "keeps undisplayed posts and drops deleted ones when the editor displayed no posts" do
        undisplayed = create(:published_installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true)
        deleted = create(:published_installment, installment_type: Installment::AUDIENCE_TYPE, seller:, shown_on_profile: true, deleted_at: Time.current)
        existing = create(:seller_profile_posts_section, seller:, shown_posts: [undisplayed.id, deleted.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [existing.id] }] })

        put :update, params: {
          sections: [{ id: existing.external_id, shown_posts: [], displayed_posts: [] }],
          tabs: [{ name: "Tab 1", sections: [existing.external_id] }],
          profile_version: seller.seller_profile.layout_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(existing.reload.shown_posts).to eq([undisplayed.id])
      end

      it "destroys sections that no tab references anymore" do
        removed = create(:seller_profile_products_section, seller:)
        kept = create(:seller_profile_products_section, seller:, header: "Old")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [removed.id, kept.id] }] })

        put :update, params: {
          sections: [{ id: kept.external_id, header: "Kept" }],
          tabs: [{ name: "Tab 1", sections: [kept.external_id] }],
          profile_version: seller.seller_profile.layout_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(seller.seller_profile_sections.sole).to eq kept
        expect(kept.reload.header).to eq("Kept")
        expect(seller.reload.seller_profile.json_data["tabs"]).to eq [{ name: "Tab 1", sections: [kept.id] }].as_json
      end

      it "rejects the save and keeps the current layout when the profile changed since it was loaded" do
        section = create(:seller_profile_products_section, seller:, header: "Section 1")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        stale_version = seller.seller_profile.layout_version

        # Another session adds a section and saves, advancing the profile's version.
        concurrent = create(:seller_profile_products_section, seller:, header: "Added elsewhere")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id, concurrent.id] }] })

        put :update, params: {
          sections: [{ id: section.external_id, header: "Renamed" }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: stale_version,
        }, as: :json

        expect(response).to redirect_to(profile_path)
        expect(flash[:alert]).to include("changed somewhere else")
        # The stale write is rejected wholesale: the other session's section and the layout survive.
        expect(SellerProfileSection.exists?(concurrent.id)).to be true
        expect(section.reload.header).to eq "Section 1"
        expect(seller.reload.seller_profile.json_data["tabs"]).to eq [{ name: "Tab 1", sections: [section.id, concurrent.id] }].as_json
      end

      it "does not reject a loaded layout after another tab changes only the theme" do
        section = create(:seller_profile_products_section, seller:, header: "Section 1")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        loaded_version = seller.seller_profile.layout_version

        seller.seller_profile.update!(background_color: "#000000", highlight_color: "#009a49")

        put :update, params: {
          sections: [{ id: section.external_id, header: "Renamed" }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: loaded_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Changes saved!")
        expect(section.reload.header).to eq "Renamed"
        expect(seller.reload.seller_profile).to have_attributes(
          background_color: "#000000",
          highlight_color: "#009a49",
        )
      end

      it "does not reject a loaded layout while an import auto-adds products to an add-new-products section" do
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        loaded_version = seller.seller_profile.layout_version

        section.update!(shown_products: [create(:product, user: seller).id])

        put :update, params: {
          sections: [{ id: section.external_id, header: "Renamed" }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: loaded_version,
        }, as: :json

        expect(flash[:notice]).to eq("Changes saved!")
        expect(section.reload.header).to eq "Renamed"
      end

      it "keeps products auto-added since the editor loaded, and still removes ones the seller unticked" do
        old_a = create(:product, user: seller)
        old_b = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [old_a.id, old_b.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        loaded_version = seller.seller_profile.layout_version
        limit = seller.links.maximum(:id)

        imported = create(:product, user: seller)
        section.update!(shown_products: section.shown_products + [imported.id])

        put :update, params: {
          sections: [{ id: section.external_id, header: "Renamed", shown_products: [old_a.external_id], shown_products_version: SellerProfileProductsSection.products_version([old_a.id, old_b.id]) }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: loaded_version,
          known_product_id_limit: limit,
        }, as: :json

        expect(flash[:notice]).to eq("Changes saved!")
        expect(section.reload).to have_attributes(header: "Renamed", shown_products: [old_a.id, imported.id])
      end

      it "writes the seller's order and appends what the import added after the page loaded" do
        first = create(:product, user: seller)
        second = create(:product, user: seller)
        third = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [first.id, second.id, third.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        loaded_version = seller.seller_profile.layout_version
        limit = seller.links.maximum(:id)

        imported = create(:product, user: seller)
        section.update!(shown_products: section.shown_products + [imported.id])

        put :update, params: {
          sections: [{
            id: section.external_id,
            # Reordered, and `second` unticked.
            shown_products: [third.external_id, first.external_id],
            shown_products_version: SellerProfileProductsSection.products_version([first.id, second.id, third.id]),
          }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: loaded_version,
          known_product_id_limit: limit,
        }, as: :json

        expect(flash[:notice]).to eq("Changes saved!")
        expect(section.reload.shown_products).to eq([third.id, first.id, imported.id])
      end

      it "rejects a save whose product list the other tab changed, which the layout version cannot see" do
        known_a = create(:product, user: seller)
        known_b = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [known_a.id, known_b.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        loaded_version = seller.seller_profile.layout_version
        limit = seller.links.maximum(:id)
        loaded_list_version = SellerProfileProductsSection.products_version([known_a.id, known_b.id])

        # The other tab unticked a product. An add-new-products list is outside the layout
        # fingerprint, so this alone leaves the profile version untouched.
        section.update!(shown_products: [known_a.id])
        expect(seller.seller_profile.reload.layout_version).to eq(loaded_version)

        put :update, params: {
          sections: [{ id: section.external_id, shown_products: [known_a.external_id, known_b.external_id], shown_products_version: loaded_list_version }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: loaded_version,
          known_product_id_limit: limit,
        }, as: :json

        expect(response).to redirect_to(profile_path)
        expect(flash[:alert]).to include("changed somewhere else")
        expect(section.reload.shown_products).to eq([known_a.id])
      end

      it "rejects a save with no list version that would drop a product it cannot account for" do
        known_a = create(:product, user: seller)
        known_b = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [known_a.id, known_b.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })

        put :update, params: {
          sections: [{ id: section.external_id, shown_products: [known_a.external_id] }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: seller.seller_profile.layout_version,
          known_product_id_limit: seller.links.maximum(:id),
        }, as: :json

        expect(response).to redirect_to(profile_path)
        expect(flash[:alert]).to include("changed somewhere else")
        expect(section.reload.shown_products).to eq([known_a.id, known_b.id])
      end

      it "still saves a page from a tab with no list version when it drops nothing" do
        known_a = create(:product, user: seller)
        known_b = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [known_a.id, known_b.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })

        put :update, params: {
          sections: [{ id: section.external_id, header: "Renamed", shown_products: [known_b.external_id, known_a.external_id] }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: seller.seller_profile.layout_version,
          known_product_id_limit: seller.links.maximum(:id),
        }, as: :json

        expect(flash[:notice]).to eq("Changes saved!")
        expect(section.reload).to have_attributes(header: "Renamed", shown_products: [known_b.id, known_a.id])
      end

      it "leaves the avatar unchanged when a product list conflict rejects the save" do
        known = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [known.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        seller.avatar.attach(file_fixture("test.png"))
        original_blob_id = seller.avatar.blob.id
        loaded_list_version = SellerProfileProductsSection.products_version(section.shown_products)

        section.update!(shown_products: [])

        new_blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
        put :update, params: {
          profile_picture_blob_id: new_blob.signed_id,
          sections: [{ id: section.external_id, shown_products: [known.external_id], shown_products_version: loaded_list_version }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: seller.seller_profile.layout_version,
          known_product_id_limit: seller.links.maximum(:id),
        }, as: :json

        expect(flash[:alert]).to include("changed somewhere else")
        expect(seller.reload.avatar.blob.id).to eq(original_blob_id)
      end

      context "when the conflict appears after the early check, before the lock" do
        let(:known) { create(:product, user: seller) }
        let!(:section) { create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [known.id]) }

        before do
          seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
          seller.avatar.attach(file_fixture("test.png"))
          @original_blob_id = seller.avatar.blob.id
          @loaded_list_version = SellerProfileProductsSection.products_version(section.shown_products)
          @loaded_version = seller.seller_profile.layout_version
          # The early check saw no conflict; the other editor saves right after it.
          allow_any_instance_of(described_class).to receive(:stale_products_list_submission?).and_return(false)
          allow_any_instance_of(described_class).to receive(:stale_layout_submission?).and_return(false)
          section.update!(shown_products: [])
        end

        let(:save_params) do
          {
            sections: [{ id: section.external_id, shown_products: [known.external_id], shown_products_version: @loaded_list_version }],
            tabs: [{ name: "Tab 1", sections: [section.external_id] }],
            profile_version: @loaded_version,
            known_product_id_limit: seller.links.maximum(:id),
          }
        end

        it "keeps the current avatar when the save replaces it" do
          new_blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")

          put :update, params: save_params.merge(profile_picture_blob_id: new_blob.signed_id), as: :json

          expect(flash[:alert]).to include("changed somewhere else")
          expect(seller.reload.avatar.blob.id).to eq(@original_blob_id)
        end

        it "keeps the current avatar when the save removes it" do
          put :update, params: save_params.merge(profile_picture_blob_id: nil), as: :json

          expect(flash[:alert]).to include("changed somewhere else")
          expect(seller.reload.avatar).to be_attached
          expect(seller.avatar.blob.id).to eq(@original_blob_id)
        end
      end

      it "rolls back a save that hits the conflict under the lock after an earlier section was written" do
        first = create(:seller_profile_products_section, seller:, header: "First", add_new_products: true, shown_products: [])
        second = create(:seller_profile_products_section, seller:, header: "Second", add_new_products: true, shown_products: [])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [first.id, second.id] }] })
        limit = seller.links.maximum(:id)
        # Early-out sees both sections clean; the locked re-check rejects the second one, after the
        # first has already been updated inside the transaction.
        allow(SellerProfileSections::SaveService).to receive(:products_list_conflict?).and_return(false, false, false, true)

        put :update, params: {
          sections: [
            { id: first.external_id, header: "First renamed", shown_products: [], shown_products_version: SellerProfileProductsSection.products_version([]) },
            { id: second.external_id, header: "Second renamed", shown_products: [], shown_products_version: SellerProfileProductsSection.products_version([]) },
          ],
          tabs: [{ name: "Tab 1", sections: [first.external_id, second.external_id] }],
          profile_version: seller.seller_profile.layout_version,
          known_product_id_limit: limit,
        }, as: :json

        expect(flash[:alert]).to include("changed somewhere else")
        expect(first.reload.header).to eq("First")
        expect(second.reload.header).to eq("Second")
      end

      it "does not re-add auto-added products once the seller turns add-new-products off" do
        section = create(:seller_profile_products_section, seller:, header: "Section 1", add_new_products: true, shown_products: [])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        loaded_version = seller.seller_profile.layout_version
        limit = seller.links.maximum(:id) || 0
        section.update!(shown_products: [create(:product, user: seller).id])

        put :update, params: {
          sections: [{ id: section.external_id, add_new_products: false, shown_products: [] }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: loaded_version,
          known_product_id_limit: limit,
        }, as: :json

        expect(section.reload).to have_attributes(add_new_products: false, shown_products: [])
      end

      it "does not reject an empty layout after another tab creates the profile with only theme changes" do
        loaded_version = seller.seller_profile.layout_version
        expect(seller.seller_profile).not_to be_persisted

        seller.seller_profile.update!(font: "Domine")

        put :update, params: {
          tabs: [{ name: "Tab 1", sections: [] }],
          profile_version: loaded_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(flash[:notice]).to eq("Changes saved!")
        expect(seller.reload.seller_profile).to have_attributes(
          font: "Domine",
          json_data: { "tabs" => [{ "name" => "Tab 1", "sections" => [] }] },
        )
      end

      it "leaves the avatar unchanged when a stale layout save is rejected" do
        seller.avatar.attach(file_fixture("test.png"))
        original_blob_id = seller.avatar.blob.id
        section = create(:seller_profile_products_section, seller:, header: "Section 1")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        stale_version = seller.seller_profile.layout_version

        # Another session edits the section, advancing the profile's version.
        section.update!(header: "Changed elsewhere")

        new_blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")

        put :update, params: {
          profile_picture_blob_id: new_blob.signed_id,
          sections: [{ id: section.external_id, header: "Renamed" }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: stale_version,
        }, as: :json

        expect(flash[:alert]).to include("changed somewhere else")
        expect(seller.reload.avatar.blob.id).to eq(original_blob_id)
      end

      it "rejects the save when a section's content was edited in another session" do
        section = create(:seller_profile_products_section, seller:, header: "Section 1")
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [section.id] }] })
        stale_version = seller.seller_profile.layout_version

        # Another session edits the section's content. That bumps the section row's updated_at, not
        # the profile's, so the version must fold in section timestamps to notice the change.
        section.update!(header: "Edited elsewhere")

        put :update, params: {
          sections: [{ id: section.external_id, header: "My rename" }],
          tabs: [{ name: "Tab 1", sections: [section.external_id] }],
          profile_version: stale_version,
        }, as: :json

        expect(response).to redirect_to(profile_path)
        expect(flash[:alert]).to include("changed somewhere else")
        expect(section.reload.header).to eq "Edited elsewhere"
      end

      it "drops tab section references that no longer resolve to a saved section" do
        kept = create(:seller_profile_products_section, seller:)

        put :update, params: {
          sections: [{ id: kept.external_id, header: "Kept" }],
          tabs: [{ name: "Tab 1", sections: [kept.external_id, temp_id] }],
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(seller.reload.seller_profile.json_data["tabs"]).to eq [{ name: "Tab 1", sections: [kept.id] }].as_json
      end

      it "does not prune sections when a tab reference can't be resolved" do
        kept = create(:seller_profile_products_section, seller:)
        also_present = create(:seller_profile_products_section, seller:)
        seller.seller_profile.update!(json_data: { tabs: [{ name: "Tab 1", sections: [kept.id, also_present.id] }] })

        put :update, params: {
          tabs: [{ name: "Tab 1", sections: [kept.external_id, temp_id] }],
          profile_version: seller.seller_profile.layout_version,
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(seller.seller_profile_sections.pluck(:id)).to match_array([kept.id, also_present.id])
      end

      it "does not keep a row for a new section that no tab references" do
        put :update, params: {
          sections: [{ id: temp_id, type: "SellerProfileSubscribeSection", button_label: "Subscribe" }],
          tabs: [{ name: "Tab 1", sections: [] }],
        }, as: :json

        expect(response).to have_http_status :see_other
        expect(seller.seller_profile_sections.count).to eq 0
      end

      it "processes rich text upsell content for sections created in the batch save" do
        product = create(:product, user: seller)
        text = {
          type: "doc",
          content: [
            { type: "paragraph", content: [{ text: "hi", type: "text" }] },
            { type: "upsellCard", attrs: { discount: nil, productId: product.external_id } },
          ],
        }

        put :update, params: {
          sections: [{ id: temp_id, type: "SellerProfileRichTextSection", text: }],
          tabs: [{ name: "Tab 1", sections: [temp_id] }],
        }, as: :json

        expect(response).to have_http_status :see_other
        upsell = Upsell.last
        expect(upsell).to be_alive
        expect(upsell.product_id).to eq(product.id)
        section = seller.seller_profile_rich_text_sections.sole
        expect(section.text["content"][1]["attrs"]["id"]).to eq(upsell.external_id)
      end

      it "rolls back the whole save when a section is invalid" do
        put :update, params: {
          user: { name: "Updated name" },
          sections: [{ id: temp_id, type: "SellerProfileProductsSection", show_filters: "i hack u :)" }],
          tabs: [{ name: "Tab 1", sections: [temp_id] }],
        }, as: :json

        expect(response).to redirect_to(profile_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to include("show_filters")
        expect(seller.reload.name).to_not eq("Updated name")
        expect(seller.seller_profile_sections.count).to eq 0
      end

      it "returns an error for an invalid section type" do
        put :update, params: {
          sections: [{ id: temp_id, type: "SellerProfileFakeSection" }],
        }, as: :json

        expect(response).to redirect_to(profile_path)
        expect(response).to have_http_status :found
        expect(flash[:alert]).to eq("Invalid section type")
        expect(seller.seller_profile_sections.count).to eq 0
      end
    end

    it "returns an error if the corresponding blob for the provided 'profile_picture_blob_id' is already removed" do
      seller.avatar.attach(file_fixture("test.png"))
      signed_id = seller.avatar.signed_id

      # Purging an ActiveStorage::Blob in test environment returns Aws::S3::Errors::AccessDenied
      allow_any_instance_of(ActiveStorage::Blob).to receive(:purge).and_return(nil)
      allow(ActiveStorage::Blob).to receive(:find_signed).with(signed_id).and_return(nil)

      seller.avatar.purge

      put :update, params: { user: { name: "New name" }, profile_picture_blob_id: signed_id }
      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :found
      expect(flash[:alert]).to eq("The logo is already removed. Please refresh the page and try again.")
    end

    it "saves the new logo and reports when the product cache enqueue cannot reach Redis" do
      create(:product, user: seller)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      allow(InvalidateProductCacheWorker).to receive(:perform_bulk).and_raise(RedisClient::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(RedisClient::CannotConnectError), user_id: seller.id).at_least(:once)

      put :update, params: { profile_picture_blob_id: blob.signed_id }

      expect(response).to redirect_to(profile_path)
      expect(flash[:notice]).to eq("Changes saved!")
      expect(seller.reload.avatar.blob.id).to eq(blob.id)
    end

    it "handles duplicate attachment gracefully when avatar is already attached with the same blob" do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: fixture_file_upload("smilie.png"),
        filename: "smilie.png",
      )
      seller.avatar.attach(blob)

      put :update, params: { profile_picture_blob_id: blob.signed_id }

      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Changes saved!")
      expect(seller.avatar.attached?).to be(true)
    end

    it "handles concurrent avatar attachment race condition" do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: fixture_file_upload("smilie.png"),
        filename: "smilie.png",
      )

      allow_any_instance_of(ActiveStorage::Attached::One).to receive(:attach).and_raise(ActiveRecord::RecordNotUnique)

      put :update, params: { profile_picture_blob_id: blob.signed_id }

      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Changes saved!")
    end

    it "regenerates the subscribe preview when the avatar changes" do
      allow_any_instance_of(User).to receive(:generate_subscribe_preview).and_call_original

      blob = ActiveStorage::Blob.create_and_upload!(
        io: fixture_file_upload("smilie.png"),
        filename: "smilie.png",
      )

      expect do
        put :update, params: {
          profile_picture_blob_id: blob.signed_id
        }
      end.to change { GenerateSubscribePreviewJob.jobs.size }.by(1)

      expect(response).to redirect_to(profile_path)
      expect(response).to have_http_status :see_other
      expect(flash[:notice]).to eq("Changes saved!")
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(seller.id)
    end
  end
end
