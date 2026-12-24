# frozen_string_literal: true

require "spec_helper"

describe "Folder archive cleanup" do
  let(:product) { create(:product, price_cents: 0) }
  let(:url_redirect) { create(:url_redirect, purchase: create(:free_purchase, link: product)) }

  before { host! DOMAIN }

  it "sends the buyer back to the download page if cleanup expires a ZIP after a ready poll" do
    files = create_list(:product_file, 2, link: product)
    folder_id = SecureRandom.uuid
    create(:rich_content, entity: product, description: [{
             "type" => "fileEmbedGroup",
             "attrs" => { "name" => "Files", "uid" => folder_id },
             "content" => files.map { |file| { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } } },
           }])
    archive = create(:product_files_archive, link: product, folder_id:, product_files: files, product_files_archive_state: "ready")
    archive.update_columns(updated_at: 31.days.ago)
    Feature.activate(DeleteUnusedProductFilesArchivesJob::FEATURE_FLAG)
    $redis.set(DeleteUnusedProductFilesArchivesJob::TRACKING_STARTED_AT_KEY, 31.days.ago.to_i)

    get url_redirect_download_archive_path(url_redirect.token, folder_id:, format: :json)
    download_url = response.parsed_body.fetch("url")
    expect(download_url).to be_present

    DeleteUnusedProductFilesArchivesJob.new.perform
    expect(archive.reload).to be_deleted

    get download_url

    expect(response).to redirect_to(url_redirect.download_page_url)
    expect(flash[:warning]).to eq("We are preparing the file for download. Please try again shortly.")
    expect(GenerateProductFilesArchivesJob).to have_enqueued_sidekiq_job(product.id, folder_id, nil)
  end

  describe "bundle ZIPs" do
    let(:bundle) { create(:product, :bundle, price_cents: 0) }
    let(:url_redirect) do
      bundle.bundle_products.each { |bundle_product| create(:product_file, link: bundle_product.product) }
      purchase = create(:free_purchase, link: bundle)
      purchase.create_artifacts_and_send_receipt!
      purchase.url_redirect
    end
    let!(:archive) do
      url_redirect.request_bundle_archive
      bundle.product_files_archives.alive.sole.tap do |archive|
        archive.mark_in_progress!
        archive.mark_ready!
        archive.update_columns(updated_at: 31.days.ago)
      end
    end

    before do
      Feature.activate(DeleteUnusedProductFilesArchivesJob::FEATURE_FLAG)
      $redis.set(DeleteUnusedProductFilesArchivesJob::TRACKING_STARTED_AT_KEY, 31.days.ago.to_i)
      $redis.set(DeleteUnusedProductFilesArchivesJob::POST_TRACKING_STARTED_AT_KEY, 31.days.ago.to_i)
    end

    it "builds the ZIP again for a buyer who asks after cleanup deleted it" do
      DeleteUnusedProductFilesArchivesJob.new.perform
      expect(archive.reload).to be_deleted

      get url_redirect_download_archive_path(url_redirect.token, format: :json)

      expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)
      expect(bundle.product_files_archives.alive.sole).to be_queueing
    end

    it "keeps a ZIP the buyer has just downloaded" do
      allow_any_instance_of(UrlRedirectsController).to receive(:signed_download_url_for_s3_key_and_filename)
        .and_return("https://example.com/bundle.zip")
      get url_redirect_download_archive_path(url_redirect.token)
      expect(response).to redirect_to("https://example.com/bundle.zip")

      DeleteUnusedProductFilesArchivesJob.new.perform

      expect(archive.reload).to be_alive
    end
  end

  it "downloads an entity ZIP without changing its retention timestamp" do
    archive = create(:product_files_archive, link: product, product_files_archive_state: "ready")
    allow_any_instance_of(UrlRedirectsController).to receive(:signed_download_url_for_s3_key_and_filename)
      .with(archive.s3_key, archive.s3_filename).and_return("https://example.com/entity.zip")

    get url_redirect_download_archive_path(url_redirect.token)

    expect(response).to redirect_to("https://example.com/entity.zip")
    expect(archive.reload.last_downloaded_at).to be_nil
  end
end
