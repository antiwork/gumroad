# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe ProductFilesUtilityController, :vcr do
  describe "GET external_link_title", :skip_ssrf_stub do
    before do
      @user = create(:user)
      # Devise builds its mappings when routes are drawn; reload them so this spec also passes when run on its own.
      Rails.application.reload_routes!
      sign_in @user
    end

    it "extracts title if valid url is passed" do
      post :external_link_title, params: { url: "https://en.wikipedia.org" }

      expect(response.parsed_body["success"]).to eq(true)
      expect(response.parsed_body["title"]).to eq("Wikipedia, the free encyclopedia")
    end

    it "falls back to 'Untitled' if title is blank" do
      post :external_link_title, params: { url: "https://drive.protonmail.com/urls/FJT6WRE0S0#SD4fDZbd1Bxy" }

      expect(response.parsed_body["success"]).to eq(true)
      expect(response.parsed_body["title"]).to eq("Untitled")
    end

    it "fails if invalid url is passed" do
      post :external_link_title, params: { url: "invalid url" }

      expect(response.parsed_body["success"]).to eq(false)
    end

    it "fails if the url is a local IP address" do
      post :external_link_title, params: { url: "http://127.0.0.1" }

      expect(response.parsed_body["success"]).to eq(false)
    end

    it "bounds the outbound fetch so a hanging host cannot outlive the Rack timeout" do
      expect(SsrfFilter).to receive(:get).with(
        "https://slow.example.com",
        hash_including(
          max_redirects: described_class::EXTERNAL_LINK_MAX_REDIRECTS,
          http_options: {
            open_timeout: described_class::EXTERNAL_LINK_OPEN_TIMEOUT_SECONDS,
            read_timeout: described_class::EXTERNAL_LINK_READ_TIMEOUT_SECONDS,
          }
        )
      ).and_return(instance_double(Net::HTTPResponse, body: "<html><head><title>Slow</title></head></html>"))

      post :external_link_title, params: { url: "https://slow.example.com" }

      expect(response.parsed_body["title"]).to eq("Slow")
    end
  end

  describe "GET download_product_files" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }

    include_context "with user signed in as admin for seller"

    it "fails if user is not logged in" do
      sign_out(seller)
      get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: ["123"] }
      expect(response).to have_http_status(:not_found)
    end

    it_behaves_like "authorize called for action", :get, :download_product_files do
      let(:record) { product }
      let(:policy_method) { :edit? }
      let(:request_params) { { product_id: product.external_id, product_file_ids: ["123"] } }
    end

    it "returns failure response if the product is not found" do
      expect { get :download_product_files, format: :json, params: { product_id: "123", product_file_ids: ["123"] } }.to raise_error(ActionController::RoutingError)
    end

    it "returns failure response if the requested product files are not found" do
      expect { get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: [] } }.to raise_error(ActionController::RoutingError)
      expect { get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: ["123", "456"] } }.to raise_error(ActionController::RoutingError)
    end

    it "returns the file download info for all requested files" do
      file1 = create(:readable_document, link: product, display_name: "file1")
      file2 = create(:streamable_video, link: product, display_name: "file2")

      allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file1, allow_unstamped: true).and_return("https://example.com/file1.pdf")
      allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file2, allow_unstamped: true).and_return("https://example.com/file2.pdf")
      get :download_product_files, format: :json, params: { product_file_ids: [file1.external_id, file2.external_id], product_id: product.external_id }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body["files"]).to eq(product.product_files.map { { "url" => "https://example.com/#{_1.display_name}.pdf", "filename" => _1.s3_filename } })
    end

    it "returns the name with the detected extension for a file stored without one" do
      file = create(:readable_document, link: product, url: "#{S3_BASE_URL}attachments/#{SecureRandom.hex}/original/Synthetic Book")
      allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file, allow_unstamped: true).and_return("https://example.com/file")

      get :download_product_files, format: :json, params: { product_file_ids: [file.external_id], product_id: product.external_id }

      expect(response.parsed_body["files"].sole["filename"]).to eq("Synthetic Book.pdf")
    end

    it "redirects to the first product file if the format is HTML" do
      file = create(:product_file, link: product)
      expect_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file, allow_unstamped: true).and_return("https://example.com/file.srt")
      get :download_product_files, format: :html, params: { product_id: product.external_id, product_file_ids: [file.external_id] }

      expect(response).to redirect_to("https://example.com/file.srt")
    end

    it "returns the download info for a library file attached to another of the seller's products" do
      library_file = create(:product_file, link: create(:product, user: seller), display_name: "library")
      allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(library_file, allow_unstamped: true).and_return("https://example.com/library.pdf")

      get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: [library_file.external_id] }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body["files"]).to eq([{ "url" => "https://example.com/library.pdf", "filename" => library_file.s3_filename }])
    end

    context "when the current user is a collaborator on the product" do
      let(:affiliate_user) { create(:user) }
      let!(:collaborator) { create(:collaborator, seller:, affiliate_user:, products: [product]) }

      before do
        sign_out(user_with_role_for_seller)
        sign_in(affiliate_user)
      end

      it "returns the file download info for the product's files" do
        file = create(:product_file, link: product, display_name: "file1")
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file, allow_unstamped: true).and_return("https://example.com/file1.pdf")

        get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: [file.external_id] }

        expect(response).to have_http_status(:success)
        expect(response.parsed_body["files"]).to eq([{ "url" => "https://example.com/file1.pdf", "filename" => file.s3_filename }])
      end

      it "does not resolve a product the current user is not a collaborator on" do
        other_product = create(:product)
        file = create(:product_file, link: other_product)

        expect do
          get :download_product_files, format: :json, params: { product_id: other_product.external_id, product_file_ids: [file.external_id] }
        end.to raise_error(ActionController::RoutingError, "Not Found")
      end

      it "does not sign a URL for a private file attached to another product of the same seller" do
        other_product = create(:product, user: seller)
        other_file = create(:product_file, link: other_product)

        expect do
          get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: [other_file.external_id] }
        end.to raise_error(ActionController::RoutingError, "Not Found")
      end
    end

    context "when the S3 file is missing" do
      let!(:file) { create(:product_file, link: product) }

      before do
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file)
          .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))
      end

      it "returns a not_found JSON response for JSON requests" do
        expect(ErrorNotifier).to receive(:notify).with(
          instance_of(Aws::S3::Errors::NotFound),
          context: { product_id: product.id, product_file_ids: [file.external_id] }
        )

        get :download_product_files, format: :json, params: { product_id: product.external_id, product_file_ids: [file.external_id] }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["error"]).to eq("This file is no longer available. Please re-upload it.")
      end

      it "redirects to the product edit page with a warning flash for HTML requests" do
        expect(ErrorNotifier).to receive(:notify).with(
          instance_of(Aws::S3::Errors::NotFound),
          context: { product_id: product.id, product_file_ids: [file.external_id] }
        )

        get :download_product_files, format: :html, params: { product_id: product.external_id, product_file_ids: [file.external_id] }

        expect(response).to redirect_to(edit_link_url(product.unique_permalink))
        expect(flash[:warning]).to eq("This file is no longer available. Please re-upload it.")
      end
    end
  end

  describe "GET read_product_file", inertia: true do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:file) { create(:readable_document, link: product, display_name: "Field guide") }

    include_context "with user signed in as admin for seller"

    before do
      allow_any_instance_of(described_class).to receive(:signed_download_url_for_s3_key_and_filename)
        .with(file.s3_key, file.s3_filename, cache_group: "read").and_return("https://example.com/read.pdf")
    end

    it "fails if user is not logged in" do
      sign_out(seller)
      get :read_product_file, params: { product_id: product.external_id, product_file_id: file.external_id }
      expect(response).to redirect_to(login_path(next: request.fullpath))
    end

    it_behaves_like "authorize called for action", :get, :read_product_file do
      let(:record) { product }
      let(:policy_method) { :edit? }
      let(:request_params) { { product_id: product.external_id, product_file_id: file.external_id } }
    end

    it "opens the reader on the seller's own PDF, with no purchase behind it" do
      get :read_product_file, params: { product_id: product.external_id, product_file_id: file.external_id }

      expect(response).to have_http_status(:success)
      expect_inertia.to render_component("UrlRedirects/Read")
      expect(inertia.props).to include(
        read_id: file.external_id,
        url: "https://example.com/read.pdf",
        url_redirect_id: "",
        purchase_id: nil,
        product_file_id: file.external_id,
        latest_media_location: nil,
        title: "Field guide",
        file_type: "pdf",
      )
    end

    it "does not open a file that is not a PDF" do
      video = create(:streamable_video, link: product)

      expect do
        get :read_product_file, params: { product_id: product.external_id, product_file_id: video.external_id }
      end.to raise_error(ActionController::RoutingError, "Not Found")
    end

    it "does not open a file of another seller" do
      other_file = create(:readable_document, link: create(:product))

      expect do
        get :read_product_file, params: { product_id: product.external_id, product_file_id: other_file.external_id }
      end.to raise_error(ActionController::RoutingError, "Not Found")
    end

    context "when the current user is a collaborator on the product" do
      let(:affiliate_user) { create(:user) }
      let!(:collaborator) { create(:collaborator, seller:, affiliate_user:, products: [product]) }

      before do
        sign_out(user_with_role_for_seller)
        sign_in(affiliate_user)
      end

      it "opens the product's own PDF" do
        get :read_product_file, params: { product_id: product.external_id, product_file_id: file.external_id }

        expect(response).to have_http_status(:success)
        expect(inertia.props[:url]).to eq("https://example.com/read.pdf")
      end

      it "does not open a PDF attached to another product of the same seller" do
        other_file = create(:readable_document, link: create(:product, user: seller))

        expect do
          get :read_product_file, params: { product_id: product.external_id, product_file_id: other_file.external_id }
        end.to raise_error(ActionController::RoutingError, "Not Found")
      end
    end

    it "sends the seller back to the editor when the stored file is gone" do
      allow_any_instance_of(described_class).to receive(:signed_download_url_for_s3_key_and_filename)
        .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))
      expect(ErrorNotifier).to receive(:notify).with(
        instance_of(Aws::S3::Errors::NotFound),
        context: { product_id: product.id, product_file_id: file.external_id }
      )

      get :read_product_file, params: { product_id: product.external_id, product_file_id: file.external_id }

      expect(response).to redirect_to(edit_link_url(product.unique_permalink))
      expect(flash[:warning]).to eq("This file is no longer available. Please re-upload it.")
    end
  end

  describe "GET download_folder_archive" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:file) { create(:product_file, link: product, display_name: "File 1") }
    let(:pdf_file) { create(:readable_document, link: product) }
    let(:video_file) { create(:streamable_video, link: product) }

    include_context "with user signed in as admin for seller"

    before do
      @archive = product.product_files_archives.new(folder_id: SecureRandom.uuid)
      @archive.product_files = product.product_files
      @archive.save!
      @archive.mark_in_progress!
      @archive.mark_ready!
    end

    it "fails if user is not logged in" do
      sign_out(seller)
      get :download_folder_archive, format: :json, params: { product_id: product.external_id, folder_id: "123" }
      expect(response).to have_http_status(:not_found)
    end

    it_behaves_like "authorize called for action", :get, :download_folder_archive do
      let(:record) { product }
      let(:policy_method) { :edit? }
      let(:request_params) { { product_id: product.external_id, folder_id: "123" } }
    end

    it "returns failure response if the product is not found" do
      expect { get :download_folder_archive, format: :json, params: { product_id: "123", folder_id: "123" } }.to raise_error(ActionController::RoutingError)
    end

    it "returns nil if the archive is not found" do
      get :download_folder_archive, format: :json, params: { product_id: product.external_id, folder_id: "123" }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body["url"]).to be_nil
    end

    it "queues a build of a missing folder archive once, however often the editor polls" do
      folder_id = SecureRandom.uuid
      create(:rich_content, entity: product, description: [
               { "type" => "fileEmbedGroup", "attrs" => { "name" => "Folder", "uid" => folder_id }, "content" => [file, pdf_file].map do |f|
                 { "type" => "fileEmbed", "attrs" => { "id" => f.external_id, "uid" => SecureRandom.uuid } }
               end }])

      3.times do
        get :download_folder_archive, format: :json, params: { product_id: product.external_id, folder_id: }
        expect(response.parsed_body["url"]).to be_nil
      end

      expect(GenerateProductFilesArchivesJob.jobs.map { _1["args"] }).to eq([[product.id, folder_id, nil]])
    end

    it "tells the editor whether a missing folder archive is being built, failed or is too large" do
      folder_id = SecureRandom.uuid
      create(:rich_content, entity: product, description: [
               { "type" => "fileEmbedGroup", "attrs" => { "name" => "Folder", "uid" => folder_id }, "content" => [file, pdf_file].map do |f|
                 { "type" => "fileEmbed", "attrs" => { "id" => f.external_id, "uid" => SecureRandom.uuid } }
               end }])
      poll = -> do
        get :download_folder_archive, format: :json, params: { product_id: product.external_id, folder_id: }
        response.parsed_body
      end

      expect(poll.call).to eq("url" => nil, "status" => "preparing", "progress" => nil)

      GenerateProductFilesArchivesJob.drain
      archive = product.product_files_archives.folder_archives.alive.find_by!(folder_id:)
      $redis.del(GenerateProductFilesArchivesJob.cooldown_key(product.id, nil, folder_id))
      archive.mark_failed!
      expect(poll.call).to eq("url" => nil, "status" => "failed", "progress" => nil)

      archive.mark_too_large!
      expect(poll.call).to eq("url" => nil, "status" => "failed", "reason" => "too_large", "progress" => nil)
    end

    it "returns the download URL if the archive is ready" do
      expect_any_instance_of(SignedUrlHelper).to receive(:download_folder_archive_url).with(@archive.folder_id, { variant_id: nil, product_id: product.external_id }).and_return("https://example.com/zip-archive.zip")
      get :download_folder_archive, format: :json, params: { product_id: product.external_id, folder_id: @archive.folder_id }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body["url"]).to eq("https://example.com/zip-archive.zip")
    end

    it "redirects to the download URL if the archive is ready and the format is HTML" do
      expect_any_instance_of(SignedUrlHelper).to receive(:signed_download_url_for_s3_key_and_filename).with(@archive.s3_key, @archive.s3_filename).and_return("https://example.com/zip-archive.zip")
      get :download_folder_archive, format: :html, params: { product_id: product.external_id, folder_id: @archive.folder_id }

      expect(response).to redirect_to("https://example.com/zip-archive.zip")
      expect(@archive.reload.last_downloaded_at).to be_within(1.minute).of(Time.current)
    end

    it "sends the seller back to the editor if cleanup expires a ready ZIP before download" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [{
               "type" => "fileEmbedGroup",
               "attrs" => { "name" => "Files", "uid" => @archive.folder_id },
               "content" => files.map { |file| { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } } },
             }])
      @archive.update_columns(updated_at: 31.days.ago)
      Feature.activate(DeleteUnusedProductFilesArchivesJob::FEATURE_FLAG)
      $redis.set(DeleteUnusedProductFilesArchivesJob::TRACKING_STARTED_AT_KEY, 31.days.ago.to_i)
      DeleteUnusedProductFilesArchivesJob.new.perform
      expect(@archive.reload).to be_deleted

      get :download_folder_archive, format: :html, params: { product_id: product.external_id, folder_id: @archive.folder_id }

      expect(response).to redirect_to("#{edit_link_url(product.unique_permalink)}/content")
      expect(flash[:warning]).to eq("We are preparing the file for download. Please try again shortly.")
      expect(GenerateProductFilesArchivesJob).to have_enqueued_sidekiq_job(product.id, @archive.folder_id, nil)
    end

    context "with variants" do
      before do
        category = create(:variant_category, link: product, title: "Versions")
        @variant = create(:variant, variant_category: category, name: "Version 1")
        @variant.product_files = product.product_files

        @variant_archive = @variant.product_files_archives.new(folder_id: SecureRandom.uuid)
        @variant_archive.product_files = @variant.product_files
        @variant_archive.save!
        @variant_archive.mark_in_progress!
        @variant_archive.mark_ready!
      end

      it "returns the download URL if the variant archive is ready" do
        expect_any_instance_of(SignedUrlHelper).to receive(:download_folder_archive_url).with(@variant_archive.folder_id, { variant_id: @variant.external_id, product_id: product.external_id }).and_return("https://example.com/zip-archive.zip")
        get :download_folder_archive, format: :json, params: { product_id: product.external_id, variant_id: @variant.external_id, folder_id: @variant_archive.folder_id }

        expect(response).to have_http_status(:success)
        expect(response.parsed_body["url"]).to eq("https://example.com/zip-archive.zip")
      end

      it "redirects to the download URL if the variant archive is ready and the format is HTML" do
        expect_any_instance_of(SignedUrlHelper).to receive(:signed_download_url_for_s3_key_and_filename).with(@variant_archive.s3_key, @variant_archive.s3_filename).and_return("https://example.com/zip-archive.zip")
        get :download_folder_archive, format: :html, params: { product_id: product.external_id, variant_id: @variant.external_id, folder_id: @variant_archive.folder_id }

        expect(response).to redirect_to("https://example.com/zip-archive.zip")
      end
    end
  end
end
