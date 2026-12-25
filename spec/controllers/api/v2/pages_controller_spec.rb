# frozen_string_literal: true

require "spec_helper"

describe Api::V2::PagesController do
  before do
    @user = create(:user, name: "Jane Doe")
    @app = create(:oauth_application, owner: create(:user))
    @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "view_profile edit_profile")
  end

  describe "GET 'index'" do
    it "returns the seller's slugged pages" do
      create(:user_page, pageable: @user, slug: "about", title: "About", content: "<p>About me</p>")
      create(:user_page, slug: "other", title: "Someone else's")

      get :index, params: { format: :json, access_token: @token.token }

      expect(response).to have_http_status(:ok)
      pages = response.parsed_body["pages"]
      expect(pages.map { _1["slug"] }).to eq(["about"])
      expect(pages.first["url"]).to eq("#{@user.subdomain_with_protocol}/about")
      expect(pages.first["content"]).to eq("<p>About me</p>")
      expect(pages.first).to have_key("custom_html")
    end

    it "returns metadata without loading every page body when requested" do
      create(:user_page, pageable: @user, slug: "about", title: "About", content: "<p>Private draft details</p>")
      create(:user_page, pageable: @user, slug: "studio", title: "Studio", content: nil, custom_html: "<main>Private studio details</main>")

      get :index, params: { format: :json, access_token: @token.token, metadata_only: "true" }

      expect(response).to have_http_status(:ok)
      pages = response.parsed_body["pages"]
      expect(pages.map { _1["slug"] }).to eq(%w[about studio])
      pages.each do |page|
        expect(page.keys).to match_array(%w[slug title url created_at updated_at])
      end
    end

    it "returns 401 without a token" do
      get :index, params: { format: :json }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "GET 'show'" do
    it "returns the page by slug" do
      create(:user_page, pageable: @user, slug: "faq", title: "FAQ", content: "<p>Q & A</p>")

      get :show, params: { format: :json, access_token: @token.token, id: "faq" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["page"]["title"]).to eq("FAQ")
      expect(response.parsed_body["page"]["content"]).to eq("<p>Q &amp; A</p>")
      expect(response.parsed_body["rendered_html"]).to include("<h1 class=\"page-title\">FAQ</h1>")
      expect(response.parsed_body["rendered_html"]).to include("<p>Q &amp; A</p>")
    end

    it "returns the stored HTML as the render for a custom HTML page" do
      create(:user_page, pageable: @user, slug: "studio", title: "Studio", content: nil, custom_html: "<h1>Studio</h1>")

      get :show, params: { format: :json, access_token: @token.token, id: "studio" }

      expect(response.parsed_body["rendered_html"]).to include("<h1>Studio</h1>")
      expect(response.parsed_body["rendered_html"]).not_to include("page-title")
    end

    it "can return source without duplicating the page body as rendered HTML" do
      create(:user_page, pageable: @user, slug: "studio", title: "Studio", content: nil, custom_html: "<h1>Studio</h1>")

      get :show, params: { format: :json, access_token: @token.token, id: "studio", source_only: "true" }

      expect(response.parsed_body["page"]["custom_html"]).to include("<h1>Studio</h1>")
      expect(response.parsed_body).not_to have_key("rendered_html")
    end

    it "reports a missing page" do
      get :show, params: { format: :json, access_token: @token.token, id: "nope" }

      expect(response.parsed_body["success"]).to eq(false)
    end
  end

  describe "POST 'create'" do
    it "creates a rich text page with a slug derived from the title" do
      post :create, params: { format: :json, access_token: @token.token, title: "My FAQ", content: "<p>Hi</p>" }

      expect(response).to have_http_status(:ok)
      page = @user.pages.last
      expect(page.slug).to eq("my-faq")
      expect(page.content).to eq("<p>Hi</p>")
    end

    it "honors an explicit slug" do
      post :create, params: { format: :json, access_token: @token.token, title: "FAQ", slug: "questions" }

      expect(@user.pages.last.slug).to eq("questions")
    end

    it "retries with a fresh slug when the insert loses a slug race" do
      create(:user_page, pageable: @user, slug: "faq", title: "FAQ", content: "<p>Someone else's</p>")
      save_attempts = 0
      allow_any_instance_of(Page).to receive(:save).and_wrap_original do |save, *args, **kwargs|
        save_attempts += 1
        raise ActiveRecord::RecordNotUnique, "Mysql2::Error: Duplicate entry 'faq' for key 'pages.index_pages_on_pageable_and_slug'" if save_attempts == 1

        save.call(*args, **kwargs)
      end

      post :create, params: { format: :json, access_token: @token.token, title: "FAQ", content: "<p>Mine</p>" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to eq(true)
      expect(response.parsed_body["page"]["slug"]).to eq("faq-2")
      expect(@user.pages.pluck(:slug)).to contain_exactly("faq", "faq-2")
    end

    it "answers an explicit slug that loses a race with the taken-slug error, not a 500" do
      create(:user_page, pageable: @user, slug: "questions", title: "FAQ", content: "<p>First</p>")
      allow_any_instance_of(Page).to receive(:save).and_raise(
        ActiveRecord::RecordNotUnique.new("Mysql2::Error: Duplicate entry 'questions' for key 'pages.index_pages_on_pageable_and_slug'")
      )

      post :create, params: { format: :json, access_token: @token.token, title: "FAQ", slug: "questions" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("success" => false, "message" => "Slug has already been taken")
      expect(@user.pages.where(slug: "questions").count).to eq(1)
    end

    it "reports a slug that keeps colliding after the retries instead of raising" do
      save_attempts = 0
      allow_any_instance_of(Page).to receive(:save).and_wrap_original do |_save, *args, **kwargs|
        save_attempts += 1
        raise ActiveRecord::RecordNotUnique, "Mysql2::Error: Duplicate entry 'faq' for key 'pages.index_pages_on_pageable_and_slug'"
      end

      post :create, params: { format: :json, access_token: @token.token, title: "FAQ" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("success" => false, "message" => "Slug has already been taken")
      expect(save_attempts).to eq(4)
    end

    it "re-raises a duplicate on an unrelated unique index" do
      error = ActiveRecord::RecordNotUnique.new("Mysql2::Error: Duplicate entry '1' for key 'pages.index_pages_on_pageable_and_root_marker'")
      allow_any_instance_of(Page).to receive(:save).and_raise(error)

      expect do
        post :create, params: { format: :json, access_token: @token.token, title: "FAQ" }
      end.to raise_error(error).and not_change(@user.pages, :count)
    end

    it "creates a page with an SEO title and description" do
      post :create, params: { format: :json, access_token: @token.token, title: "FAQ", seo_title: "Questions about Jane's prints", seo_description: "Shipping, sizes and returns." }

      page = @user.pages.last
      expect(page.seo_title).to eq("Questions about Jane's prints")
      expect(page.seo_description).to eq("Shipping, sizes and returns.")
    end

    it "lets the seller opt a page into Article structured data" do
      post :create, params: { format: :json, access_token: @token.token, title: "Guide", article_structured_data_enabled: "true" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["page"]["article_structured_data_enabled"]).to eq(true)
      expect(@user.pages.last.article_structured_data_enabled?).to eq(true)
    end

    it "rejects an invalid explicit slug" do
      post :create, params: { format: :json, access_token: @token.token, title: "FAQ", slug: "Bad Slug!" }

      expect(response.parsed_body["success"]).to eq(false)
      expect(@user.pages.count).to eq(0)
    end

    it "requires a title" do
      post :create, params: { format: :json, access_token: @token.token, content: "<p>Hi</p>" }

      expect(response.parsed_body["success"]).to eq(false)
    end

    it "requires the write scope" do
      read_only = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "view_profile")

      post :create, params: { format: :json, access_token: read_only.token, title: "FAQ" }

      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a broad account-scope token without edit_profile" do
      # The v2 base controller accepts the legacy `account` scope as a fallback for
      # doorkeeper_authorize!; page writes must still demand edit_profile itself.
      broad = create("doorkeeper/access_token", application: @app, resource_owner_id: @user.id, scopes: "account")

      post :create, params: { format: :json, access_token: broad.token, title: "FAQ", content: "<p>Hi</p>" }

      expect(response).to have_http_status(:forbidden)
      expect(@user.pages.count).to eq(0)
    end

    it "creates a custom HTML page when the feature is enabled" do
      Feature.activate_user(:custom_html_pages, @user)

      post :create, params: { format: :json, access_token: @token.token, title: "Studio", custom_html: "<h1>Studio</h1>" }

      page = @user.pages.last
      expect(page.custom_html).to include("<h1>Studio</h1>")
      expect(page.content).to be_nil
    end

    it "refuses custom HTML without the feature" do
      post :create, params: { format: :json, access_token: @token.token, title: "Studio", custom_html: "<h1>Studio</h1>" }

      expect(response.parsed_body["success"]).to eq(false)
      expect(@user.pages.count).to eq(0)
    end

    it "refuses both content and custom_html at once" do
      post :create, params: { format: :json, access_token: @token.token, title: "X", content: "<p>a</p>", custom_html: "<p>b</p>" }

      expect(response.parsed_body["success"]).to eq(false)
    end
  end

  describe "PUT 'update'" do
    let!(:page) { create(:user_page, pageable: @user, slug: "about", title: "About", content: "<p>Old</p>") }

    it "updates title and content" do
      put :update, params: { format: :json, access_token: @token.token, id: "about", title: "About me", content: "<p>New</p>" }

      expect(page.reload.title).to eq("About me")
      expect(page.content).to eq("<p>New</p>")
    end

    it "switches a rich text page to custom HTML, clearing content" do
      Feature.activate_user(:custom_html_pages, @user)

      put :update, params: { format: :json, access_token: @token.token, id: "about", custom_html: "<h1>Takeover</h1>" }

      expect(page.reload.custom_html).to include("<h1>Takeover</h1>")
      expect(page.content).to be_nil
    end

    it "clears custom_html when switching back to rich text, even with empty content" do
      Feature.activate_user(:custom_html_pages, @user)
      page.update!(content: nil, custom_html: "<h1>Takeover</h1>")

      put :update, params: { format: :json, access_token: @token.token, id: "about", content: "" }

      expect(page.reload.custom_html).to be_nil
      expect(page.content).to be_nil
    end

    it "sets the SEO title and description" do
      put :update, params: { format: :json, access_token: @token.token, id: "about", seo_title: "About Jane", seo_description: "Who I am." }

      expect(response.parsed_body["page"]).to include("seo_title" => "About Jane", "seo_description" => "Who I am.")
      expect(page.reload.seo_title).to eq("About Jane")
      expect(page.seo_description).to eq("Who I am.")
    end

    it "clears an SEO field sent blank and leaves an omitted one alone" do
      page.update!(seo_title: "About Jane", seo_description: "Who I am.")

      put :update, params: { format: :json, access_token: @token.token, id: "about", seo_title: "" }

      expect(page.reload.seo_title).to be_nil
      expect(page.seo_description).to eq("Who I am.")
    end

    it "turns Article data off when the seller sends false" do
      page.update!(article_structured_data_enabled: true)

      put :update, params: { format: :json, access_token: @token.token, id: "about", article_structured_data_enabled: "false" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["page"]["article_structured_data_enabled"]).to eq(false)
      expect(page.reload.article_structured_data_enabled?).to eq(false)
    end

    it "rejects an ambiguous Article data setting" do
      put :update, params: { format: :json, access_token: @token.token, id: "about", article_structured_data_enabled: "perhaps" }

      expect(response.parsed_body).to include("success" => false, "message" => "article_structured_data_enabled must be true or false.")
      expect(page.reload.article_structured_data_enabled?).to eq(false)
    end

    it "rejects an SEO field that is not a string" do
      put :update, params: { format: :json, access_token: @token.token, id: "about", seo_description: { text: "x" } }

      expect(response.parsed_body).to include("success" => false, "message" => "seo_description must be a string.")
      expect(page.reload.seo_description).to be_nil
    end

    it "reports an SEO title over the limit" do
      put :update, params: { format: :json, access_token: @token.token, id: "about", seo_title: "a" * (Page::MAX_SEO_TITLE_LENGTH + 1) }

      expect(response.parsed_body["success"]).to eq(false)
      expect(page.reload.seo_title).to be_nil
    end

    it "cannot touch another seller's page" do
      create(:user_page, slug: "theirs", title: "Not yours")

      put :update, params: { format: :json, access_token: @token.token, id: "theirs", title: "Hijack" }

      expect(response.parsed_body["success"]).to eq(false)
    end
  end

  describe "DELETE 'destroy'" do
    it "deletes the page" do
      create(:user_page, pageable: @user, slug: "about", title: "About")

      expect do
        delete :destroy, params: { format: :json, access_token: @token.token, id: "about" }
      end.to change { @user.pages.count }.by(-1)
    end
  end
end
