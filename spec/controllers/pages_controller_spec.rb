# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe PagesController, type: :controller, inertia: true do
  let(:seller) { create(:named_seller) }

  include_context "with user signed in as admin for seller"

  # Attach the seller's storefront share image the way a save does, from a
  # direct-uploaded blob.
  def attach_share_image(profile)
    profile.share_image.attach(
      io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
      filename: "smilie.png",
      content_type: "image/png"
    )
    profile.save!
  end

  it_behaves_like "authorize called for controller", PagePolicy do
    let(:record) { :page }
    let(:request_params) { { slug: "about" } }
    let!(:page) { create(:user_page, pageable: seller, slug: "about", title: "About") }
  end

  describe "GET index" do
    let!(:page) { create(:user_page, pageable: seller, slug: "about", title: "About") }

    it "lists the seller's pages with the profile entry pinned" do
      get :index

      expect(response).to be_successful
      expect(inertia.component).to eq("Pages/Index")
      expect(inertia.props[:pages].map { _1[:slug] }).to eq(["about"])
      expect(inertia.props[:profile][:username]).to eq(seller.username)
    end

    it "counts only live products' custom pages for the product-pages row" do
      # A live product with a custom page counts; a live product without one
      # and a deleted product with one don't.
      with_page = create(:product, user: seller)
      with_page.custom_html = "<h1>Landing</h1>"
      with_page.save!
      create(:product, user: seller)
      deleted = create(:product, user: seller, deleted_at: Time.current)
      deleted.custom_html = "<h1>Gone</h1>"
      deleted.save!

      get :index

      expect(inertia.props[:product_pages_count]).to eq(1)
    end

    it "does not include another seller's pages" do
      create(:user_page, slug: "other", title: "Other")

      get :index

      expect(inertia.props[:pages].map { _1[:slug] }).to eq(["about"])
    end
  end

  describe "POST create" do
    it "creates a page with a slug derived from the title" do
      post :create, params: { title: "My FAQ", content: "<p>Q & A</p>" }

      page = seller.pages.last
      expect(page.slug).to eq("my-faq")
      expect(page.title).to eq("My FAQ")
      expect(response).to redirect_to(edit_page_path("my-faq"))
    end

    it "numbers the slug on collision" do
      create(:user_page, pageable: seller, slug: "my-faq", title: "My FAQ")

      post :create, params: { title: "My FAQ", content: "<p>Second</p>" }

      expect(seller.pages.order(:id).last.slug).to eq("my-faq-2")
    end

    it "skips reserved slugs so a page never shadows a storefront route" do
      post :create, params: { title: "Posts", content: "<p>Shadow?</p>" }

      expect(seller.pages.last.slug).to eq("posts-2")
    end

    it "retries with a numbered slug when the insert loses a slug race" do
      create(:user_page, pageable: seller, slug: "my-faq", title: "My FAQ")
      save_attempts = 0
      allow_any_instance_of(Page).to receive(:save).and_wrap_original do |save, *args, **kwargs|
        save_attempts += 1
        raise ActiveRecord::RecordNotUnique, "Mysql2::Error: Duplicate entry 'my-faq' for key 'pages.index_pages_on_pageable_and_slug'" if save_attempts == 1

        save.call(*args, **kwargs)
      end

      post :create, params: { title: "My FAQ", content: "<p>Second</p>" }

      expect(response).to redirect_to(edit_page_path("my-faq-2"))
      expect(seller.pages.order(:id).last.slug).to eq("my-faq-2")
    end

    it "shows the form error when the slug keeps colliding after the retries" do
      allow_any_instance_of(Page).to receive(:save).and_raise(
        ActiveRecord::RecordNotUnique.new("Mysql2::Error: Duplicate entry 'my-faq' for key 'pages.index_pages_on_pageable_and_slug'")
      )

      post :create, params: { title: "My FAQ", content: "<p>Second</p>" }

      expect(response).to redirect_to(new_page_path)
      expect(seller.pages.count).to eq(0)
    end

    it "rejects a blank title" do
      post :create, params: { title: "", content: "<p>Hi</p>" }

      expect(seller.pages.count).to eq(0)
      expect(response).to redirect_to(new_page_path)
    end
  end

  describe "GET edit" do
    let!(:page) { create(:user_page, pageable: seller, slug: "about", title: "About", content: "<p>Hi</p>") }

    it "renders the editor with the page's props" do
      get :edit, params: { slug: "about" }

      expect(response).to be_successful
      expect(inertia.component).to eq("Pages/Edit")
      expect(inertia.props[:page][:slug]).to eq("about")
      expect(inertia.props[:is_profile]).to eq(false)
    end

    it "renders the profile default-template view for the profile slug" do
      get :edit, params: { slug: "profile" }

      expect(response).to be_successful
      expect(inertia.props[:is_profile]).to eq(true)
    end

    it "passes the page's search fields and what a blank field falls back to" do
      page.update!(seo_description: "Who I am.")

      get :edit, params: { slug: "about" }

      expect(inertia.props[:page]).to include(seo_title: "", seo_description: "Who I am.",
                                              default_seo_title: "About — #{seller.name_or_username}", default_seo_description: nil)
      expect(inertia.props[:seo_max_lengths]).to eq(title: Page::MAX_SEO_TITLE_LENGTH, description: Page::MAX_SEO_DESCRIPTION_LENGTH)
    end

    it "passes the home page's search fields from the seller profile" do
      seller.update!(bio: "I make prints.")
      seller.seller_profile.update!(seo_title: "Prints by Jane")
      attach_share_image(seller.seller_profile)

      get :edit, params: { slug: "profile" }

      expect(inertia.props[:page]).to include(seo_title: "Prints by Jane", seo_description: "",
                                              share_image_url: seller.seller_profile.share_image_url,
                                              default_seo_title: seller.name_or_username, default_seo_description: "I make prints.")
    end

    it "redirects to the list for an unknown slug" do
      get :edit, params: { slug: "nope" }

      expect(response).to redirect_to(pages_path)
    end

    # The preview's products responder defaults an omitted limit with this; the slice endpoint
    # rejects a request without one, so a missing prop breaks every offset-only page.
    it "passes MAX_ITEMS so the preview bridge defaults its limit like the live wrapper" do
      aggregate_failures do
        ["about", "profile"].each do |slug|
          get :edit, params: { slug: }
          expect(inertia.props[:products_page_limit]).to eq(Pages::ProfileData::MAX_ITEMS), "missing for #{slug}"
        end
      end
    end
  end

  describe "PATCH update" do
    let!(:page) { create(:user_page, pageable: seller, slug: "about", title: "About", content: "<p>Old</p>") }

    it "updates title and content" do
      patch :update, params: { slug: "about", title: "About me", content: "<p>New</p>" }

      expect(page.reload.title).to eq("About me")
      expect(page.content).to eq("<p>New</p>")
    end

    it "refuses to overwrite a custom HTML page from the editor" do
      page.update!(custom_html: "<h1>Agent-built</h1>")

      patch :update, params: { slug: "about", title: "About me", content: "<p>Manual edit</p>" }

      expect(page.reload.content).to eq("<p>Old</p>")
    end

    it "updates the search fields of a rich text page" do
      patch :update, params: { slug: "about", title: "About", content: "<p>Old</p>", seo_title: "About Jane", seo_description: "Who I am." }

      expect(page.reload).to have_attributes(seo_title: "About Jane", seo_description: "Who I am.")
    end

    it "updates only the search fields of a custom HTML page" do
      page.update!(content: nil, custom_html: "<h1>Agent-built</h1>")

      patch :update, params: { slug: "about", title: "Renamed", seo_title: "Agent-built page" }

      expect(page.reload).to have_attributes(title: "About", seo_title: "Agent-built page")
      expect(page.custom_html).to include("<h1>Agent-built</h1>")
    end

    it "cannot update another seller's page" do
      other = create(:user_page, slug: "mine", title: "Not yours")

      patch :update, params: { slug: "mine", title: "Hijack", content: "" }

      expect(other.reload.title).to eq("Not yours")
      expect(response).to redirect_to(pages_path)
    end

    it "never writes over the profile entry" do
      patch :update, params: { slug: "profile", title: "Nope", content: "" }

      expect(response).to redirect_to(pages_path)
    end

    it "saves the home page's search fields to the seller profile" do
      patch :update, params: { slug: "profile", seo_title: "Prints by Jane", seo_description: "Hand-lettered prints." }

      expect(seller.seller_profile.reload).to have_attributes(seo_title: "Prints by Jane", seo_description: "Hand-lettered prints.")
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "rejects a home page search title over the limit" do
      patch :update, params: { slug: "profile", seo_title: "a" * (Page::MAX_SEO_TITLE_LENGTH + 1) }

      expect(SellerProfile.where(seller:).pluck(:seo_title)).to all(be_nil)
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "attaches the storefront share image from an uploaded blob" do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
        filename: "smilie.png",
        content_type: "image/png"
      )

      patch :update, params: { slug: "profile", share_image_signed_blob_id: blob.signed_id }

      expect(seller.seller_profile.reload.share_image).to be_attached
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "removes the share image when the value is blank" do
      attach_share_image(seller.seller_profile)

      patch :update, params: { slug: "profile", share_image_signed_blob_id: "" }

      expect(seller.reload.seller_profile.share_image).to_not be_attached
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "leaves the share image alone when the field is not submitted" do
      attach_share_image(seller.seller_profile)

      patch :update, params: { slug: "profile", seo_title: "Prints by Jane" }

      expect(seller.seller_profile.reload.share_image).to be_attached
    end

    it "keeps the current share image when the search title in the same save is rejected" do
      attach_share_image(seller.seller_profile)
      current_blob = seller.seller_profile.share_image.blob
      blob = ActiveStorage::Blob.create_and_upload!(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
        filename: "replacement.png",
        content_type: "image/png"
      )

      patch :update, params: { slug: "profile", seo_title: "a" * (Page::MAX_SEO_TITLE_LENGTH + 1), share_image_signed_blob_id: blob.signed_id }

      expect(seller.seller_profile.reload.share_image.blob).to eq(current_blob)
      expect(blob.attachments).to be_empty
    end

    it "reports a share image upload whose bytes never reached storage" do
      blob = ActiveStorage::Blob.create_before_direct_upload!(
        filename: "cover.png", byte_size: 6, checksum: Digest::MD5.base64digest("pixels"), content_type: "image/png"
      )

      patch :update, params: { slug: "profile", share_image_signed_blob_id: blob.signed_id }

      expect(seller.reload.seller_profile.share_image).to_not be_attached
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "refuses a blob that is already attached elsewhere" do
      other_user = create(:user)
      other_user.avatar.attach(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
        filename: "smilie.png",
        content_type: "image/png"
      )

      patch :update, params: { slug: "profile", share_image_signed_blob_id: other_user.avatar.blob.signed_id }

      expect(seller.reload.seller_profile.share_image).to_not be_attached
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "reports an unusable signed blob id instead of saving it" do
      patch :update, params: { slug: "profile", share_image_signed_blob_id: "not-a-signed-blob" }

      expect(seller.reload.seller_profile.share_image).to_not be_attached
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "rejects a share image that is not a JPG or PNG" do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "test.pdf")),
        filename: "test.pdf",
        content_type: "application/pdf"
      )

      patch :update, params: { slug: "profile", share_image_signed_blob_id: blob.signed_id }

      expect(seller.reload.seller_profile.share_image).to_not be_attached
      expect(response).to redirect_to(edit_page_path("profile"))
    end

    it "removes the profile's custom HTML takeover, restoring the default template" do
      seller.custom_html = "<h1>Takeover</h1>"
      seller.save!

      patch :update, params: { slug: "profile", remove_custom_html: true }

      expect(seller.reload.custom_html).to be_nil
      expect(response).to redirect_to(edit_page_path("profile"))
    end
  end

  describe "DELETE destroy" do
    let!(:page) { create(:user_page, pageable: seller, slug: "about", title: "About") }

    it "deletes the page" do
      expect do
        delete :destroy, params: { slug: "about" }
      end.to change { seller.pages.count }.by(-1)
    end

    it "never deletes the profile entry" do
      delete :destroy, params: { slug: "profile" }

      expect(response).to redirect_to(pages_path)
      expect(seller.pages.count).to eq(1)
    end
  end

  describe "GET preview" do
    let!(:page) { create(:user_page, pageable: seller, slug: "about", title: "About", custom_html: "<h1>Agent-built</h1><script>window.ok = true;</script>") }

    it "renders the page's custom HTML same-origin with the strict CSP" do
      get :preview, params: { slug: "about" }

      expect(response).to be_successful
      expect(response.body).to include("Agent-built")
      csp = response.headers["Content-Security-Policy"]
      expect(csp).to include("sandbox allow-scripts")
      expect(csp).not_to include("allow-same-origin")
      expect(csp).to include("default-src 'none'")
    end

    it "injects the follow bridge so a data-gumroad-follow form doesn't native-submit and navigate the preview frame away" do
      get :preview, params: { slug: "about" }

      expect(response.body).to include("data-gumroad-follow-bridge")
    end

    it "injects the products bridge on the profile preview so paginated catalogue pages render here too" do
      seller.update!(custom_html: "<h1>Home takeover</h1>")

      get :preview, params: { slug: "profile" }

      expect(response.body).to include("data-gumroad-products-bridge")
    end

    it "gives a profile page that remembers its visitors a storage object that stores nothing" do
      Feature.activate_user(:custom_page_storage_bridge, seller)
      seller.update!(custom_html: '<script>gumroadStorage.getItem("seen").then(console.log);</script>')

      get :preview, params: { slug: "profile" }

      expect(response.body).to include("data-gumroad-storage-bridge")

      seller.update!(custom_html: "<h1>Home takeover</h1>")

      get :preview, params: { slug: "profile" }

      expect(response.body).not_to include("data-gumroad-storage-bridge")
    end

    it "renders the profile's custom HTML takeover for the profile slug" do
      seller.custom_html = "<h1>Home takeover</h1>"
      seller.save!

      get :preview, params: { slug: "profile" }

      expect(response).to be_successful
      expect(response.body).to include("Home takeover")
    end

    # The live embed serves gumroad-data and, when the page references it, gumroad-prices;
    # a preview without them renders a catalog-driven page as an empty storefront.
    it "serves the profile preview with the same payloads as the live embed" do
      create(:product, user: seller, name: "Cool thing", price_cents: 1400)
      seller.update!(custom_html: %(<main><script>document.getElementById("gumroad-prices")</script></main>))

      get :preview, params: { slug: "profile" }

      expect(response.body).to include(%(id="gumroad-data"))
      prices = JSON.parse(response.body[%r{<script id="gumroad-prices"[^>]*>(.*?)</script>}m, 1])
      expect(prices.values.first["price"]).to eq("$14")
      # Prices derive from the requester's IP, so the preview response must never be shared.
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "omits the price payload when the profile page references none" do
      seller.update!(custom_html: "<h1>Home takeover</h1>")

      get :preview, params: { slug: "profile" }

      expect(response.body).to include(%(id="gumroad-data"))
      expect(response.body).not_to include("gumroad-prices")
    end

    it "keeps slugged previews payload-free, matching their live embed" do
      get :preview, params: { slug: "about" }

      expect(response.body).not_to include(%(id="gumroad-data"))
      expect(response.body).not_to include("gumroad-prices")
    end

    it "renders the styled public document for a rich text page" do
      page.update!(custom_html: nil, content: "<p>Rich text</p>")

      get :preview, params: { slug: "about" }

      expect(response).to be_successful
      expect(response.body).to include("<h1 class=\"page-title\">About</h1>")
      expect(response.body).to include("<p>Rich text</p>")
    end

    it "404s for the profile slug without a custom HTML takeover (the editor frames the live storefront instead)" do
      seller.custom_html = nil
      seller.save!

      get :preview, params: { slug: "profile" }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET products" do
    before do
      seller.update!(custom_html: "<h1>Home takeover</h1>")
      # Deterministic created_at values so the ordering assertion can't flake on ties.
      @products = 4.times.map { |i| create(:product, user: seller, name: "Product #{i}", created_at: Time.utc(2026, 1, 1) + i.minutes) }
    end

    it "answers the preview bridge with the same slice the public endpoint serves" do
      get :products, params: { slug: "profile", offset: 1, limit: 2 }

      expect(response).to be_successful
      body = response.parsed_body
      expect(body["success"]).to be(true)
      expect(body["products_total"]).to eq(4)
      expect(body["products"].map { |p| p["name"] }).to eq([@products[2].name, @products[1].name])
    end

    it "rejects a non-integer or negative offset/limit" do
      aggregate_failures do
        [{ offset: -1, limit: 2 }, { offset: "abc", limit: 2 }, { offset: 0, limit: 0 }, { offset: 0 }].each do |bad_params|
          get :products, params: bad_params.merge(slug: "profile")
          expect(response).to have_http_status(:bad_request), "expected 400 for #{bad_params.inspect}"
        end
      end
    end

    it "is never cacheable by shared caches — the prices half derives from the visitor's IP" do
      get :products, params: { slug: "profile", offset: 0, limit: 1 }

      expect(response.headers["Cache-Control"]).to include("private")
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    # Slugged pages are served without the catalogue payload, so their preview has no
    # bridge to answer.
    it "404s for a slugged page" do
      create(:user_page, pageable: seller, slug: "about", title: "About", custom_html: "<h1>About</h1>")

      get :products, params: { slug: "about", offset: 0, limit: 1 }

      expect(response).to have_http_status(:not_found)
    end

    # The seller lands here right after a save, so a replica read could serve a slice that
    # disagrees with the first page the preview just rendered.
    it "reads from the primary, like the public landing endpoints" do
      expect(ApplicationRecord).to receive(:connected_to).with(role: :writing).and_call_original

      get :products, params: { slug: "profile", offset: 0, limit: 1 }
    end

    it "serves the signed-in seller's catalogue regardless of any request param" do
      other = create(:user, username: "someoneelse")
      create(:product, user: other, name: "Not mine")

      get :products, params: { slug: "profile", offset: 0, limit: Pages::ProfileData::MAX_ITEMS, username: other.username, user_id: other.id }

      expect(response.parsed_body["products"].map { |p| p["name"] }).not_to include("Not mine")
      expect(response.parsed_body["products_total"]).to eq(4)
    end
  end
end
