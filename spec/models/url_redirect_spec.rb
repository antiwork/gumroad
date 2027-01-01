# frozen_string_literal: true

require "spec_helper"

describe UrlRedirect do
  before do
    allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
    @good_kindle_email = "maxwell_1234@kindle.com"
  end

  it "has a token that is unique" do
    url_redirect = create(:url_redirect)
    expect(url_redirect.token).to_not be(nil)
    expect(url_redirect.token.size).to be > 10
  end

  describe "referenced_link" do
    describe "test purchase" do
      before do
        @product = create(:product)
        @url_redirect = create(:url_redirect, link: @product, purchase: nil)
      end

      it "returns the correct link" do
        expect(@url_redirect.referenced_link).to eq @product
      end
    end

    describe "imported_customer" do
      before do
        @product = create(:product)
        @imported_customer = create(:imported_customer, link: @product, importing_user: @product.user)
        @url_redirect = create(:url_redirect, link: @product, imported_customer: @imported_customer, purchase: nil)
      end

      it "returns the correct link for an imported_customer without a url_redirect" do
        expect(@url_redirect.referenced_link).to eq @product
      end
    end

    describe "normal purchase" do
      before do
        @product = create(:product)
        @purchase = create(:purchase, link: @product)
        @url_redirect = create(:url_redirect, purchase: @purchase)
      end

      it "returns the correct link" do
        expect(@url_redirect.referenced_link).to eq @product
      end
    end
  end

  describe "url" do
    before do
      @url_redirect = create(:url_redirect)
    end

    it "returns the correct url" do
      expect(@url_redirect.url).to eq "http://#{DOMAIN}/r/#{@url_redirect.token}"
    end
  end

  describe "redirect_or_s3_location" do
    describe "imported_customer" do
      before do
        @product = create(:product)
        @imported_customer = create(:imported_customer, link: @product, importing_user: @product.user)
        travel_to(Time.current)
      end

      it "returns the right url when there is no provided url redirect for and installment" do
        @url_redirect = create(:url_redirect, link: @product, imported_customer: @imported_customer, purchase: nil)
        @installment = create(:installment, link: @product, installment_type: "product")
        @product.product_files << create(
          :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/manual.pdf"
        )
        expect(@url_redirect.redirect_or_s3_location).to eq @url_redirect.signed_location_for_file(@product.alive_product_files.first)
      end

      it "returns the file url for an external link file" do
        @url_redirect = create(:url_redirect, link: @product, purchase: nil)
        @product.product_files << create(:product_file, url: "http://gumroad.com", filetype: "link")
        expect(@url_redirect.redirect_or_s3_location).to eq @url_redirect.signed_location_for_file(@product.alive_product_files.first)
      end

      it "returns the right url when there is no provided url redirect for an installment and there are multiple files" do
        @url_redirect = create(:url_redirect, link: @product, imported_customer: @imported_customer, purchase: nil)
        @installment = create(:installment, link: @product, installment_type: "product")
        3.times do
          @product.product_files << create(
            :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/manual.pdf"
          )
        end
        expect(@url_redirect.redirect_or_s3_location).to eq @url_redirect.download_page_url
      end

      it "returns the right url when there is a provided url redirect for an installment" do
        @installment = create(:installment, link: @product, installment_type: "product")
        url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4"
        @installment.product_files << create(:product_file, link: nil, installment: @installment, url:)
        @installment_url_redirect = create(:url_redirect, installment: @installment, imported_customer: @imported_customer, link: @product)
        @product.product_files << create(:product_file, url:)
        url = "https://d3t5lixau6dhwk.cloudfront.net/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4?response-content-disposition="
        url += "attachment&Expires=1414098718&Signature=gidpQSe4zFcVs5K9fTzno4wb3RTJrDlwX3s4I4zC1FVaNNSDmMlUj2Vqkaa8S7X7mE4Ep4BHtn+"
        url += "ZZa8aEJ4WM4JC4fXQJLElrR4XNNOq8UfXsVX6CwNGLeZQue1rCpq9Gj3anqml5zj1jrSGr3qGk6P4eeKJy6y1D5XF51CE0no=&Key-Pair-Id=APKAISH5PKOS7WQUJ6SA"
        expect_any_instance_of(UrlRedirect).to receive(:signed_download_url_for_s3_key_and_filename)
          .with("attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4", "chapter1.mp4", { is_video: true }).and_return(url)
        url =  "https://d3t5lixau6dhwk.cloudfront.net/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4?response-content-disposition="
        url += "attachment&Expires=1414098718&Signature=gidpQSe4zFcVs5K9fTzno4wb3RTJrDlwX3s4I4zC1FVaNNSDmMlUj2Vqkaa8S7X7mE4Ep4BHtn+ZZa8"
        url += "aEJ4WM4JC4fXQJLElrR4XNNOq8UfXsVX6CwNGLeZQue1rCpq9Gj3anqml5zj1jrSGr3qGk6P4eeKJy6y1D5XF51CE0no=&Key-Pair-Id=APKAISH5PKOS7WQUJ6SA"
        expect(@installment_url_redirect.redirect_or_s3_location)
          .to eq(url)
      end
    end

    it "does not sign the original upload when the only file still needs a stamp" do
      product = create(:product)
      product.product_files << create(:readable_document, pdf_stamp_enabled: true)
      url_redirect = create(:url_redirect, link: product)

      expect(url_redirect.redirect_or_s3_location).to eq(url_redirect.download_page_url)
    end
  end

  describe "#is_file_downloadable" do
    let(:product) { create(:product) }
    let(:url_redirect) { create(:url_redirect, link: product) }

    it "returns false if product is a rental and file is streamable" do
      url_redirect.update!(is_rental: true)
      product_file = create(:streamable_video, link: product)

      expect(url_redirect.is_file_downloadable?(product_file)).to eq(false)
    end

    it "returns false if file is an external link" do
      product_file = create(:external_link, link: product)

      expect(url_redirect.is_file_downloadable?(product_file)).to eq(false)
    end

    it "returns false if file is stream-only" do
      product_file = create(:streamable_video, stream_only: true, link: product)

      expect(url_redirect.is_file_downloadable?(product_file)).to eq(false)
    end

    it "returns true if file can be downloaded" do
      product_file = create(:readable_document, link: product)

      expect(url_redirect.is_file_downloadable?(product_file)).to eq(true)
    end

    # The mobile purchases list maps every file of every purchase through this check.
    it "does not look up grants for a file whose downloads are on" do
      product_file = create(:readable_document, link: product)
      queries = []
      record_query = ->(*, payload) { queries << payload[:sql] }

      ActiveSupport::Notifications.subscribed(record_query, "sql.active_record") do
        url_redirect.is_file_downloadable?(product_file)
      end

      expect(queries.grep(/product_file_download_grants/)).to be_empty
    end

    context "when this buyer was granted the file" do
      let(:product_file) { create(:streamable_video, stream_only: true, link: product) }

      before { create(:product_file_download_grant, url_redirect:, product_file:) }

      it "returns true for a file the seller made stream-only" do
        expect(url_redirect.is_file_downloadable?(product_file)).to eq(true)
      end

      it "leaves a second stream-only file of the same product unreadable as a download" do
        other_file = create(:streamable_video, stream_only: true, link: product)

        expect(url_redirect.is_file_downloadable?(other_file)).to eq(false)
      end

      it "returns false for a rental" do
        url_redirect.update!(is_rental: true)

        expect(url_redirect.is_file_downloadable?(product_file)).to eq(false)
      end

      it "lists a download url in this buyer's mobile file data only" do
        other_redirect = create(:url_redirect, purchase: create(:purchase, link: product))

        expect(url_redirect.mobile_product_file_json_data(product_file)[:download_url]).to include("/#{url_redirect.token}/")
        expect(other_redirect.mobile_product_file_json_data(product_file)).not_to have_key(:download_url)
      end

      it "returns false once the grant is revoked" do
        url_redirect.product_file_download_grants.destroy_all

        expect(UrlRedirect.find(url_redirect.id).is_file_downloadable?(product_file)).to eq(false)
      end
    end

    it "returns false for an external link even when granted" do
      product_file = create(:external_link, link: product)
      create(:product_file_download_grant, url_redirect:, product_file:)

      expect(url_redirect.reload.is_file_downloadable?(product_file)).to eq(false)
    end
  end

  describe "#entity_archive" do
    before do
      @product = create(:product)
      @url_redirect = create(:url_redirect, link: @product, purchase: create(:purchase, link: @product, purchaser: create(:user)))
      create(:product_files_archive, link: @product, product_files_archive_state: :ready)
      @last_product_files_archive = create(:product_files_archive, link: @product, product_files_archive_state: :ready)
    end

    it "returns the most recent archive" do
      expect(@url_redirect.entity_archive).to eq(@last_product_files_archive)
    end

    it "returns nil if product has stampable pdfs" do
      @product.product_files << create(:readable_document, pdf_stamp_enabled: true)

      expect(@url_redirect.entity_archive).to eq(nil)
    end

    it "returns the ZIP that matches the purchase when the product became a bundle" do
      bundle = create(:product, :bundle)
      earlier_redirect = create(:url_redirect, link: bundle, purchase: create(:purchase, link: bundle))
      own_archive = bundle.product_files_archives.create!(product_files: [create(:product_file, link: bundle)], product_files_archive_state: "ready")
      bundle.bundle_products.each { create(:product_file, link: _1.product) }
      bundle_purchase = create(:purchase, link: bundle)
      bundle_purchase.create_artifacts_and_send_receipt!
      bundle_purchase.url_redirect.request_bundle_archive
      bundle_archive = bundle.product_files_archives.last
      bundle_archive.mark_in_progress!
      bundle_archive.mark_ready!

      expect(bundle_purchase.url_redirect.entity_archive).to eq(bundle_archive)
      expect(earlier_redirect.entity_archive).to eq(own_archive)

      own_archive.mark_deleted!

      expect(earlier_redirect.entity_archive).to be_nil
    end
  end

  describe "#folder_archive" do
    before do
      @product = create(:product)
      @folder_id = SecureRandom.uuid
      folder_archive1 = @product.product_files_archives.create!(folder_id: @folder_id)
      folder_archive1.mark_in_progress!
      folder_archive1.mark_ready!

      @folder_archive2 = @product.product_files_archives.create!(folder_id: @folder_id)
      @folder_archive2.mark_in_progress!
      @folder_archive2.mark_ready!

      purchase = create(:purchase, link: @product, purchaser: create(:user))
      @url_redirect = create(:url_redirect, link: @product, purchase:)
    end

    it "returns the most recent archive" do
      expect(@url_redirect.folder_archive(@folder_id)).to eq(@folder_archive2)
    end

    it "returns nil if product has stampable pdfs" do
      @product.product_files << create(:readable_document, pdf_stamp_enabled: true)

      expect(UrlRedirect.find(@url_redirect.id).folder_archive(@folder_id)).to eq(nil)
    end
  end

  describe "#bundle_archive" do
    let(:buyer) { create(:user) }
    let(:bundle) { create(:product, :bundle) }
    let(:bundle_purchase) { create(:purchase, purchaser: buyer, link: bundle) }

    def add_member_files(stampable: false)
      bundle.bundle_products.each_with_index do |bundle_product, index|
        attrs = { link: bundle_product.product, display_name: "file-#{index}" }
        if stampable && index.zero?
          create(:readable_document, pdf_stamp_enabled: true, **attrs)
        else
          create(:product_file, **attrs)
        end
      end
    end

    it "keeps the bundle's own files in the archive and leaves out a member's stampable pdf" do
      add_member_files(stampable: true)
      own_file = create(:product_file, link: bundle, display_name: "bundle-own")
      bundle_purchase.create_artifacts_and_send_receipt!
      redirect = bundle_purchase.url_redirect

      stamped_ids = bundle.bundle_products.flat_map { |bundle_product| bundle_product.product.product_files.alive.filter_map { _1.id if _1.must_be_pdf_stamped? } }
      file_ids = redirect.bundle_archive_product_files.map(&:id)

      expect(stamped_ids).not_to be_empty
      expect(file_ids).to include(own_file.id)
      expect(file_ids & stamped_ids).to be_empty
      expect(redirect.bundle_archive_omits_granted_files?).to eq(true)
    end

    it "includes the bundle's own files alongside the members'" do
      add_member_files
      own_file = create(:product_file, link: bundle, display_name: "bundle-own")
      bundle_purchase.create_artifacts_and_send_receipt!

      file_ids = bundle_purchase.url_redirect.bundle_archive_product_files.map(&:id)
      member_file_ids = bundle.bundle_products.flat_map { |bundle_product| bundle_product.product.product_files.alive.map(&:id) }

      expect(file_ids).to match_array(member_file_ids + [own_file.id])
    end

    it "leaves the bundle's own deleted files out of the archive" do
      add_member_files
      own_file = create(:product_file, link: bundle, display_name: "bundle-own")
      bundle_purchase.create_artifacts_and_send_receipt!
      own_file.mark_deleted!

      expect(bundle_purchase.url_redirect.bundle_archive_product_files.map(&:id)).not_to include(own_file.id)
    end

    it "keeps the members' files in the archive when the bundle's own file is a stampable pdf" do
      add_member_files
      create(:readable_document, pdf_stamp_enabled: true, link: bundle, display_name: "stamped-own")
      bundle_purchase.create_artifacts_and_send_receipt!

      file_ids = bundle_purchase.url_redirect.bundle_archive_product_files.map(&:id)

      expect(file_ids).to match_array(bundle.bundle_products.flat_map { |bundle_product| bundle_product.product.product_files.alive.map(&:id) })
    end

    it "does not include files from another purchase of the same bundle" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!
      original_product_ids = bundle_purchase.product_purchases.map(&:link_id)

      removed_bundle_product = bundle.bundle_products.first
      removed_bundle_product.mark_deleted!
      new_bundle_product = create(:bundle_product, bundle:)
      create(:product_file, link: new_bundle_product.product, display_name: "new-file")
      repeat_purchase = create(:purchase, purchaser: buyer, link: bundle)
      repeat_purchase.create_artifacts_and_send_receipt!

      files_for_original_token = bundle_purchase.url_redirect.bundle_archive_product_files
      expect(files_for_original_token.map(&:link_id)).to match_array(original_product_ids)
      expect(files_for_original_token.map(&:link_id)).not_to include(new_bundle_product.product_id)
    end

    def entity_archive_count
      ProductFilesArchive.alive.where(link_id: bundle.id, folder_id: nil).count
    end

    it "does not queue a replacement ZIP while a too-large archive is inside its retry window" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!
      redirect = bundle_purchase.url_redirect
      redirect.request_bundle_archive
      redirect.matching_bundle_archives(redirect.bundle_archive_product_files).each(&:mark_too_large!)
      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 1.hour.ago) }

      expect { redirect.request_bundle_archive }.not_to change { entity_archive_count }
    end

    it "retries a too-large archive once its retry window has passed instead of spending the failure budget" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!
      redirect = bundle_purchase.url_redirect
      redirect.request_bundle_archive
      redirect.matching_bundle_archives(redirect.bundle_archive_product_files).each(&:mark_too_large!)
      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 25.hours.ago) }

      expect { redirect.request_bundle_archive }.to change { entity_archive_count }.by(1)
      expect(bundle.product_files_archives.alive.order(:id).last).to be_queueing
    end

    it "widens the too-large retry window as attempts accumulate" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!
      redirect = bundle_purchase.url_redirect
      bundle_files = redirect.bundle_archive_product_files
      3.times { redirect.product_files_archives.create!(product_files: bundle_files).mark_too_large! }
      expect(entity_archive_count).to eq(3)

      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 25.hours.ago) }
      expect { redirect.request_bundle_archive }.not_to change { entity_archive_count }

      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 4.days.ago - 1.hour) }
      expect { redirect.request_bundle_archive }.to change { entity_archive_count }.by(1)
    end

    it "caps the too-large retry window at a week" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!
      redirect = bundle_purchase.url_redirect
      bundle_files = redirect.bundle_archive_product_files
      8.times { redirect.product_files_archives.create!(product_files: bundle_files).mark_too_large! }

      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 6.days.ago) }
      expect { redirect.request_bundle_archive }.not_to change { entity_archive_count }

      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 8.days.ago) }
      expect { redirect.request_bundle_archive }.to change { entity_archive_count }.by(1)
    end

    it "follows the failed-archive retry rules when the latest attempt failed after an older too-large one" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!
      redirect = bundle_purchase.url_redirect
      bundle_files = redirect.bundle_archive_product_files
      3.times { redirect.product_files_archives.create!(product_files: bundle_files).mark_too_large! }
      redirect.product_files_archives.alive.each { _1.update_columns(updated_at: 2.days.ago) }
      redirect.product_files_archives.create!(product_files: bundle_files).mark_failed!

      expect { redirect.request_bundle_archive }.to change { entity_archive_count }.by(1)
    end

    it "never starts a build when the ZIP is only read" do
      add_member_files
      bundle_purchase.create_artifacts_and_send_receipt!

      expect { bundle_purchase.url_redirect.bundle_archive }.not_to change { entity_archive_count }
    end

    describe "#bundle_archive_offered?" do
      let(:redirect) { bundle_purchase.url_redirect }
      # Each check reads the records again, as a page load does: a redirect keeps its list of files.
      let(:offered) { -> { UrlRedirect.find(redirect.id).bundle_archive_offered? } }

      before do
        add_member_files
        bundle_purchase.create_artifacts_and_send_receipt!
      end

      it "is true until every attempt to build the ZIP has failed" do
        expect(offered.call).to eq(true)

        bundle_files = redirect.bundle_archive_product_files
        2.times { redirect.product_files_archives.create!(product_files: bundle_files).mark_failed! }
        expect(offered.call).to eq(false)
      end

      it "is false when the files are over the size limit of a bundle ZIP" do
        largest = bundle.bundle_products.first.product.product_files.sole
        largest.update!(size: UpdateProductFilesArchiveWorker::BUNDLE_ARCHIVE_FILE_SIZE_LIMIT)
        expect(offered.call).to eq(true)

        create(:product_file, link: bundle, size: 1)
        expect(offered.call).to eq(false)
      end

      it "is false without files, and for the seller's test purchase" do
        ProductFile.where(id: redirect.bundle_archive_product_files).find_each(&:mark_deleted!)
        expect(offered.call).to eq(false)

        create(:product_file, link: bundle)
        expect(offered.call).to eq(true)
        bundle_purchase.update_columns(purchase_state: "test_successful")
        expect(offered.call).to eq(false)
      end
    end

    describe "#request_bundle_archive" do
      let(:redirect) { bundle_purchase.url_redirect }

      before do
        add_member_files
        bundle_purchase.create_artifacts_and_send_receipt!
      end

      it "starts a build and reports it as preparing until it is ready" do
        expect(redirect.request_bundle_archive).to eq([nil, { status: "preparing", progress: nil }])
        archive = bundle.product_files_archives.alive.entity_archives.sole

        archive.mark_in_progress!
        archive.mark_ready!

        expect(redirect.request_bundle_archive).to eq([archive, { status: "ready", progress: 1.0 }])
        expect(entity_archive_count).to eq(1)
      end

      context "when the seller replaces a ZIP after the buyer was promised an email" do
        let(:old_build) { bundle.product_files_archives.alive.entity_archives.sole }

        before do
          files = redirect.bundle_archive_product_files
          files.update_all(size: 4096)
          files.first.update!(size: UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES + 1)
          expect(redirect.request_bundle_archive.last).to include(email: true)
          old_build.mark_deleted!
          files.first.update!(size: 4096)
        end

        it "sends the email when the replacement is already ready" do
          redirect.request_bundle_archive
          replacement = bundle.product_files_archives.alive.entity_archives.sole
          replacement.mark_in_progress!
          replacement.mark_ready!

          expect { SendProductFilesArchiveEmailsJob.new.perform(old_build.id) }
            .to have_enqueued_mail(CustomerMailer, :zip_ready).with(redirect.id)
        end

        it "keeps the buyer on the old waitlist until the transfer succeeds" do
          allow_any_instance_of(ProductFilesArchive).to receive(:add_to_email_waitlist).and_return(false)
          expect { SendProductFilesArchiveEmailsJob.new.perform(old_build.id) }.to raise_error(/replacement waitlist/)
          expect(old_build.waiting_buyer_ids(2)).to eq([redirect.id])

          allow_any_instance_of(ProductFilesArchive).to receive(:add_to_email_waitlist).and_call_original
          SendProductFilesArchiveEmailsJob.new.perform(old_build.id)
          replacement = bundle.product_files_archives.alive.entity_archives.sole
          expect(replacement.waiting_buyer_ids(2)).to eq([redirect.id])
          expect(old_build.waiting_buyer_ids(2)).to be_empty
        end

        it "keeps the email promise when the replacement is below the threshold" do
          expect(redirect.bundle_archive_product_files.sum(&:size)).to be < UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES
          SendProductFilesArchiveEmailsJob.new.perform(old_build.id)
          replacement = bundle.product_files_archives.alive.entity_archives.sole
          replacement.mark_in_progress!
          replacement.mark_ready!

          expect { SendProductFilesArchiveEmailsJob.new.perform(replacement.id) }
            .to have_enqueued_mail(CustomerMailer, :zip_ready).with(redirect.id)
        end
      end

      it "lets the buyer request a new build when the first enqueue fails" do
        allow(UpdateProductFilesArchiveWorker).to receive(:client_push).and_raise(Redis::CannotConnectError)
        expect { redirect.request_bundle_archive }.to raise_error(Redis::CannotConnectError)
        expect(bundle.product_files_archives.alive.entity_archives.sole).to be_failed

        allow(UpdateProductFilesArchiveWorker).to receive(:client_push).and_call_original
        expect(redirect.request_bundle_archive.last).to include(status: "preparing")
        build = bundle.product_files_archives.alive.entity_archives.last
        expect(UpdateProductFilesArchiveWorker).to have_enqueued_sidekiq_job(build.id)
      end

      it "waits for the current ZIP if a member changes after the old ZIP becomes ready" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", -1)
        expect(redirect.request_bundle_archive.last).to include(email: true)
        old = bundle.product_files_archives.alive.entity_archives.sole
        old.mark_in_progress!
        old.mark_ready!
        redirect.bundle_archive_product_files.first.update!(display_name: "Updated file")
        expect(redirect.bundle_archive).to be_nil

        expect { SendProductFilesArchiveEmailsJob.new.perform(old.id) }.not_to have_enqueued_mail(CustomerMailer)
        replacement = bundle.product_files_archives.alive.entity_archives.last
        expect(replacement.id).not_to eq(old.id)
        replacement.mark_in_progress!
        replacement.mark_ready!
        expect { SendProductFilesArchiveEmailsJob.new.perform(replacement.id) }
          .to have_enqueued_mail(CustomerMailer, :zip_ready).with(redirect.id)
      end

      %i[failed too_large].each do |state|
        it "emails the updated bundle when the previous ZIP becomes #{state}" do
          stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", -1)
          expect(redirect.request_bundle_archive.last).to include(email: true)
          old = bundle.product_files_archives.alive.entity_archives.sole
          old.mark_in_progress!
          redirect.bundle_archive_product_files.first.update!(display_name: "Updated file")
          old.public_send("mark_#{state}!")

          expect { SendProductFilesArchiveEmailsJob.new.perform(old.id) }
            .to change { bundle.product_files_archives.count }.by(1)
            .and have_enqueued_mail(CustomerMailer, :zip_failed).exactly(0).times
          replacement = bundle.product_files_archives.alive.entity_archives.last
          replacement.mark_in_progress!
          replacement.mark_ready!
          expect { SendProductFilesArchiveEmailsJob.new.perform(replacement.id) }
            .to have_enqueued_mail(CustomerMailer, :zip_ready).with(redirect.id).once
        end
      end

      it "sends the ready link if another poll replaced a failed build before the email job ran" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", -1)
        expect(redirect.request_bundle_archive.last).to include(email: true)
        failed_build = bundle.product_files_archives.alive.entity_archives.sole
        failed_build.mark_failed!
        # Another buyer starts the replacement without joining its waitlist.
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", 100.megabytes)
        redirect.request_bundle_archive
        replacement = bundle.product_files_archives.alive.entity_archives.last
        expect(replacement).not_to eq(failed_build)
        replacement.mark_in_progress!
        replacement.mark_ready!

        expect { SendProductFilesArchiveEmailsJob.new.perform(failed_build.id) }
          .to have_enqueued_mail(CustomerMailer, :zip_ready).with(redirect.id)
          .and have_enqueued_mail(CustomerMailer, :zip_failed).exactly(0).times
      end

      it "sends a terminal failure without starting another build from the email job" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", -1)
        expect(redirect.request_bundle_archive.last).to include(email: true)
        failed_build = bundle.product_files_archives.alive.entity_archives.sole
        failed_build.mark_failed!

        expect { SendProductFilesArchiveEmailsJob.new.perform(failed_build.id) }
          .to have_enqueued_mail(CustomerMailer, :zip_failed).with(redirect.id)
          .and change { bundle.product_files_archives.count }.by(0)
      end

      it "persists the ZIP URL before it dispatches the buyer's build" do
        allow(UpdateProductFilesArchiveWorker).to receive(:client_push).and_wrap_original do |original, item|
          expect(ProductFilesArchive.find(item.fetch("args").first).url).to be_present
          original.call(item)
        end

        expect(redirect.request_bundle_archive.last).to include(status: "preparing")
      end

      it "reports a ZIP too large to build" do
        redirect.request_bundle_archive
        bundle.product_files_archives.alive.entity_archives.sole.mark_too_large!

        expect(redirect.request_bundle_archive).to eq([nil, { status: "failed", reason: "too_large", progress: nil }])
      end

      it "puts the buyer on the email waitlist when the files are over the email threshold" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", redirect.bundle_archive_product_files.sum { _1.size.to_i } - 1)

        expect(redirect.request_bundle_archive).to eq([nil, { status: "preparing", progress: nil, email: true }])
        build = bundle.product_files_archives.alive.entity_archives.sole
        expect(build.waiting_buyer_ids(2)).to eq([redirect.id])
      end

      it "emails a buyer who joins the waitlist just as the build finishes" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", redirect.bundle_archive_product_files.sum { _1.size.to_i } - 1)
        redirect.request_bundle_archive
        build = bundle.product_files_archives.alive.entity_archives.sole
        build.mark_in_progress!
        allow_any_instance_of(ProductFilesArchive).to receive(:add_to_email_waitlist).and_wrap_original do |original, *args|
          ProductFilesArchive.find(build.id).mark_ready!
          original.call(*args)
        end

        redirect.request_bundle_archive

        expect(SendProductFilesArchiveEmailsJob).to have_enqueued_sidekiq_job(build.id)
      end

      it "waits for the current build after Redis loses its progress" do
        redirect.request_bundle_archive
        build = bundle.product_files_archives.alive.entity_archives.sole
        build.mark_in_progress!
        $redis.del(UpdateProductFilesArchiveWorker.progress_key(build.id))

        expect(redirect.request_bundle_archive).to eq([nil, { status: "preparing", progress: nil }])
        expect(entity_archive_count).to eq(1)
      end

      it "leaves the buyer off the email waitlist under the email threshold" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", redirect.bundle_archive_product_files.sum { _1.size.to_i })

        expect(redirect.request_bundle_archive).to eq([nil, { status: "preparing", progress: nil }])
        expect(bundle.product_files_archives.alive.entity_archives.sole.waiting_buyer_ids(1)).to be_empty
      end

      it "only promises an email after Sidekiq accepts the delivery check" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", -1)
        allow(SendProductFilesArchiveEmailsJob).to receive(:perform_in).and_return(nil)
        expect(redirect.request_bundle_archive.last).not_to include(:email)

        allow(SendProductFilesArchiveEmailsJob).to receive(:perform_in).and_call_original
        expect(redirect.request_bundle_archive.last).to include(email: true)
      end

      it "promises no email when the waitlist cannot be written" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", -1)
        allow($redis).to receive(:sadd?).and_raise(Redis::CannotConnectError)

        expect(redirect.request_bundle_archive).to eq([nil, { status: "preparing", progress: nil }])
      end
    end
  end

  describe "streaming" do
    before do
      @product = create(:product)
      @product.product_files << create(
        :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/episode1.mp4"
      )
      @product.product_files << create(
        :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/episode2.mp4"
      )
      @product.product_files << create(
        :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/manual.pdf"
      )
      @product.save!
      @url_redirect = create(:url_redirect, link: @product, purchase: nil)
    end

    it "creates the right signed url for a file" do
      signed_s3_url = @url_redirect.signed_location_for_file(@product.product_files.first)
      expect(signed_s3_url).to match(/X-Amz-Signature=/)
      expect(signed_s3_url).to match(/episode1/)
      expect(signed_s3_url).to_not match(/episode2/)
      expect(signed_s3_url).to_not match(/manual/)
    end

    it "creates the correct signed URL for a stamped pdf" do
      pdf_product_file = @product.product_files.alive.pdf.last
      pdf_product_file.update!(pdf_stamp_enabled: true)
      url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/stamped_manual.pdf"
      @url_redirect.stamped_pdfs.create!(product_file: pdf_product_file, url:)
      signed_s3_url = @url_redirect.signed_location_for_file(pdf_product_file)
      expect(signed_s3_url).to match(/X-Amz-Signature=/)
      expect(signed_s3_url).to match(/stamped_manual/)
    end

    it "does not sign the original upload when a stampable PDF has no stamped copy" do
      pdf_product_file = @product.product_files.alive.pdf.last
      pdf_product_file.update!(pdf_stamp_enabled: true)

      expect(@url_redirect.signed_location_for_file(pdf_product_file)).to be_nil
      expect(@url_redirect.signed_location_for_file(pdf_product_file, allow_unstamped: true)).to match(/manual/)
    end

    it "names the stamped copy of a file typed from its bytes with the detected extension" do
      pdf_product_file = create(:readable_document, link: @product, url: "#{S3_BASE_URL}attachments/#{SecureRandom.hex}/original/Synthetic Book", pdf_stamp_enabled: true)
      create(:stamped_pdf, url_redirect: @url_redirect, product_file: pdf_product_file, url: "#{S3_BASE_URL}attachments/#{SecureRandom.hex}/original/Synthetic Book_stamped")
      allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1)
      allow_any_instance_of(Aws::S3::Object).to receive(:presigned_url) { |_, _, options| options[:response_content_disposition] }

      expect(@url_redirect.signed_location_for_file(pdf_product_file)).to eq('attachment; filename="Synthetic Book_stamped.pdf"')
    end
  end

  describe "product_file_json_data_for_mobile" do
    context "when there is an associated purchase" do
      it "contains the purchase information if there is an associated purchase" do
        product = create(:product)
        product.product_files << create(
          :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/6996320f4de6424990904fcda5808cef/original/Don&amp;#39;t Stop.mp3"
        )
        product.product_files << create(
          :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/a1a5b8c8c38749e2b3cb27099a817517/original/Alice&#39;s Adventures in Wonderland.pdf"
        )
        purchase = create(:free_purchase, link: product, purchaser: create(:user))
        url_redirect = create(:url_redirect, link: product, purchase:)

        product_json = url_redirect.product_json_data
        expect(product_json[:purchased_at]).to eq purchase.created_at
        expect(product_json[:user_id]).to eq purchase.purchaser.external_id
      end

      it "includes deprecated `custom_delivery_url` attribute" do
        product = create(:product)
        purchase = create(:purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)

        expect(url_redirect.product_json_data).to include(custom_delivery_url: nil)
      end

      it "bulk-loads the latest media locations with a single query instead of one per file" do
        product = create(:product)
        files = create_list(:readable_document, 5, link: product)
        product.product_files = files
        purchase = create(:free_purchase, link: product, purchaser: create(:user))
        url_redirect = create(:url_redirect, link: product, purchase:)

        consumed_at = Time.current.change(usec: 0)
        files.first(3).each_with_index do |file, index|
          create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                  product_file_id: file.id, product_id: product.id, location: index + 1, consumed_at:)
        end

        media_location_queries = []
        counter = lambda do |*, payload|
          sql = payload[:sql].to_s
          media_location_queries << sql if sql.start_with?("SELECT") && sql.include?("media_locations")
        end

        file_data = nil
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          file_data = url_redirect.product_file_json_data_for_mobile
        end

        expect(media_location_queries.size).to eq(1)

        locations_by_file_id = file_data.index_by { |data| data[:id] }
        files.first(3).each_with_index do |file, index|
          expect(locations_by_file_id[file.external_id][:latest_media_location]).to eq(
            location: index + 1, unit: MediaLocation::Unit::PAGE_NUMBER, timestamp: consumed_at
          )
        end
        files.last(2).each do |file|
          expect(locations_by_file_id[file.external_id][:latest_media_location]).to be_nil
        end
      end

      it "uses the newest web CFI instead of older native progress" do
        product = create(:product)
        epub = create(:epub_product_file, link: product, pagelength: 13)
        purchase = create(:free_purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)
        mobile_location = create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                                  product_file_id: epub.id, product_id: product.id,
                                                  platform: Platform::ANDROID, location: 4, consumed_at: 2.hours.ago)
        web_location = create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                               product_file_id: epub.id, product_id: product.id, platform: Platform::WEB,
                                               location: 75, epub_cfi: "epubcfi(/6/8!/4/2/1:0)", consumed_at: 1.hour.ago)

        file_data = url_redirect.product_file_json_data_for_mobile.sole

        expect(file_data[:content_length]).to eq(13)
        expect(file_data[:latest_media_location]).to eq(
          location: 4,
          unit: MediaLocation::Unit::PAGE_NUMBER,
          timestamp: web_location.consumed_at
        )
        expect(file_data[:latest_media_location][:timestamp]).to be > mobile_location.consumed_at
        expect(file_data[:latest_epub_location]).to eq(
          cfi: web_location.epub_cfi,
          percentage: 75,
          page_number: 4,
          completed: false,
          timestamp: web_location.consumed_at
        )
      end

      it "derives legacy mobile progress from the latest web CFI" do
        product = create(:product)
        epub = create(:epub_product_file, link: product, pagelength: 13)
        purchase = create(:free_purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)
        web_location = create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                               product_file_id: epub.id, product_id: product.id, platform: Platform::WEB,
                                               location: 75, epub_cfi: "epubcfi(/6/8!/4/2/1:0)")

        file_data = url_redirect.product_file_json_data_for_mobile.sole

        expect(file_data[:latest_media_location]).to eq(
          location: 4,
          unit: MediaLocation::Unit::PAGE_NUMBER,
          timestamp: web_location.consumed_at
        )
        expect(file_data[:latest_epub_location]).to include(page_number: 4, percentage: 75, completed: false)
      end

      it "drops EPUB percentage progress after the file is replaced with a PDF" do
        product = create(:product)
        file = create(:epub_product_file, link: product, pagelength: 13)
        purchase = create(:free_purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)
        create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                product_file_id: file.id, product_id: product.id, platform: Platform::WEB,
                                location: 75, epub_cfi: "epubcfi(/6/8!/4/2/1:0)")
        file.update!(
          url: "#{S3_BASE_URL}specs/billion-dollar-company-chapter-0.pdf",
          filetype: "pdf",
          filegroup: "document"
        )
        file.reload

        file_data = url_redirect.product_file_json_data_for_mobile.sole

        expect(file.latest_media_location_for(purchase)).to be_nil
        expect(file_data[:latest_media_location]).to be_nil
        expect(file_data[:latest_epub_location]).to be_nil
      end
    end
  end

  describe "#video_files_playlist" do
    let(:product) { create(:product) }
    let(:file2) { create(:product_file, link: product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4", position: 3) }
    let(:file4) { create(:product_file, link: product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/4/original/chapter4.mp4", position: 0) }
    let(:file1) { create(:product_file, link: product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/1/original/chapter1.mp4", position: 2) }
    let(:file3) { create(:product_file, link: product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/3/original/chapter3.mp4", position: 1) }

    before do
      allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)

      product.product_files = [file2, file4, file1, file3]
      product.save!
    end

    context "when the purchased product has rich content" do
      let(:rich_content_description) do [
        { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] },
        { "type" => "fileEmbed", "attrs" => { "id" => file1.external_id, "uid" => SecureRandom.uuid } },
        { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "World" }] },
        { "type" => "fileEmbed", "attrs" => { "id" => file2.external_id, "uid" => SecureRandom.uuid } },
        { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Lorem ipsum" }] },
        { "type" => "fileEmbed", "attrs" => { "id" => file3.external_id, "uid" => SecureRandom.uuid } },
        { "type" => "fileEmbed", "attrs" => { "id" => file4.external_id, "uid" => SecureRandom.uuid } },
      ] end

      context "when the purchase is associated with the product" do
        let(:purchase) { build(:purchase, link: product) }
        let(:url_redirect) { create(:url_redirect, link: product, purchase:) }
        let!(:rich_content) { create(:product_rich_content, entity: product, description: rich_content_description) }

        it "returns the video files playlist with files ordered by how they appear in the product-level rich content" do
          video_playlist = url_redirect.video_files_playlist(file1)[:playlist]
          expect(video_playlist.size).to eq 4
          expect(video_playlist[0][:sources][1]).to include file1.s3_filename
          expect(video_playlist[1][:sources][1]).to include file2.s3_filename
          expect(video_playlist[2][:sources][1]).to include file3.s3_filename
          expect(video_playlist[3][:sources][1]).to include file4.s3_filename
        end
      end

      context "when the purchase is associated with a product variant" do
        let(:category) { create(:variant_category, link: product) }
        let(:variant1) { create(:variant, variant_category: category, product_files: [file1, file3, file4, file2]) }
        let(:variant2) { create(:variant, variant_category: category, product_files: [file2]) }
        let(:purchase) { build(:purchase, link: product, variant_attributes: [variant1]) }
        let(:url_redirect) { create(:url_redirect, link: product, purchase:) }
        let!(:variant1_rich_content) { create(:product_rich_content, entity: variant1, description: rich_content_description) }
        let!(:variant2_rich_content) { create(:product_rich_content, entity: variant2, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] }, { "type" => "fileEmbed", "attrs" => { "id" => file2.external_id, "uid" => SecureRandom.uuid } }]) }

        it "returns the video files playlist with files ordered by how they appear in the variant-level rich content" do
          video_playlist = url_redirect.video_files_playlist(file1)[:playlist]
          expect(video_playlist.size).to eq 4
          expect(video_playlist[0][:sources][1]).to include file1.s3_filename
          expect(video_playlist[1][:sources][1]).to include file2.s3_filename
          expect(video_playlist[2][:sources][1]).to include file3.s3_filename
          expect(video_playlist[3][:sources][1]).to include file4.s3_filename
        end
      end
    end

    it "returns the video files playlist with files ordered by their position for an installment" do
      installment = create(:installment)
      files = [file2, file4, file1, file3]
      # These shapes are declared product-owned for the product examples above, and a
      # file belongs to exactly one parent — so hand ownership to the post.
      files.each { |file| file.update!(link: nil, installment:) }
      installment.product_files = files
      url_redirect = create(:installment_url_redirect, installment:)
      url_redirect_id = url_redirect.id

      video_playlist = url_redirect.video_files_playlist(file2)[:playlist]
      expect(video_playlist.size).to eq 4
      expect(video_playlist[0][:sources][1]).to include file4.s3_filename
      expect(video_playlist[1][:sources][1]).to include file3.s3_filename
      expect(video_playlist[2][:sources][1]).to include file1.s3_filename
      expect(video_playlist[3][:sources][1]).to include file2.s3_filename

      [file1, file2, file3, file4].each_with_index do |file, index|
        file.position = index
        file.save!
      end

      url_redirect = UrlRedirect.find(url_redirect_id) # clears the cached #alive_product_files
      video_playlist = url_redirect.video_files_playlist(file2)[:playlist]
      expect(video_playlist.size).to eq 4
      expect(video_playlist[0][:sources][1]).to include file1.s3_filename
      expect(video_playlist[1][:sources][1]).to include file2.s3_filename
      expect(video_playlist[2][:sources][1]).to include file3.s3_filename
      expect(video_playlist[3][:sources][1]).to include file4.s3_filename
    end

    it "sets the `index_to_play` to 0 if there are no files to include" do
      url_redirect = create(:url_redirect, link: product, purchase: build(:purchase, link: product))
      product.product_files.destroy_all

      expect(url_redirect.video_files_playlist(file2)[:index_to_play]).to eq(0)
    end

    it "sets the `index_to_play` to 0 if the initial_product_file is not a part of the products belonging to the UrlRedirect" do
      url_redirect = create(:url_redirect, link: product, purchase: build(:purchase, link: product))

      expect(url_redirect.video_files_playlist(create(:product_file))[:index_to_play]).to eq(0)
    end

    it "bulk-loads subtitle files and media locations instead of querying once per video" do
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, link: product, purchase:)

      files = [file1, file2, file3, file4]
      files.each { |file| create(:subtitle_file, product_file: file, language: "English (#{file.id})") }

      consumed_at = Time.current.change(usec: 0)
      files.first(2).each_with_index do |file, index|
        create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                product_file_id: file.id, product_id: product.id,
                                location: index + 1, consumed_at:)
      end

      subtitle_queries = []
      media_location_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        next unless sql.start_with?("SELECT")
        subtitle_queries << sql if sql.include?("subtitle_files")
        media_location_queries << sql if sql.include?("media_locations")
      end

      playlist = nil
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        playlist = url_redirect.video_files_playlist(file1)[:playlist]
      end

      expect(subtitle_queries.size).to eq(1)
      expect(media_location_queries.size).to eq(1)

      expect(playlist.size).to eq(4)
      playlist_by_external_id = playlist.index_by { |video| video[:external_id] }
      files.each do |file|
        subtitle_file = file.alive_subtitle_files.sole
        track = playlist_by_external_id[file.external_id][:tracks].sole
        expect(track[:label]).to eq("English (#{file.id})")
        expect(track[:file]).to eq(
          Rails.application.routes.url_helpers.url_redirect_subtitle_file_vtt_path(url_redirect.token, file.external_id, subtitle_file.external_id)
        )
      end
      files.first(2).each_with_index do |file, index|
        expect(playlist_by_external_id[file.external_id][:latest_media_location]).to eq(
          location: index + 1, unit: MediaLocation::Unit::SECONDS, timestamp: consumed_at
        )
      end
      files.last(2).each do |file|
        expect(playlist_by_external_id[file.external_id][:latest_media_location]).to be_nil
      end
    end

    it "keeps resume positions when an installment redirect falls through to the product's files" do
      purchase = create(:purchase, link: product)
      installment = create(:installment, link: product)
      url_redirect = installment.generate_url_redirect_for_purchase(purchase)

      # The installment has no alive files of its own, so alive_product_files serves
      # the product's files — watch positions recorded on those files must survive.
      expect(installment.has_files?).to eq(false)

      consumed_at = Time.current.change(usec: 0)
      create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                              product_file_id: file1.id, product_id: product.id,
                              location: 42, consumed_at:)

      playlist = url_redirect.video_files_playlist(file1)[:playlist]
      playlist_by_external_id = playlist.index_by { |video| video[:external_id] }

      expect(playlist_by_external_id[file1.external_id][:latest_media_location]).to eq(
        location: 42, unit: MediaLocation::Unit::SECONDS, timestamp: consumed_at
      )
    end
  end

  describe "#hls_playlist_or_smil_xml_path" do
    before do
      @product = create(:product)
      @product_file = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4")
      @product.product_files << @product_file
      @url_redirect = create(:url_redirect, link: @product, purchase: nil)
      allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
    end

    it "returns the HLS playlist path when the file is marked as transcoded for HLS" do
      @product_file.update!(is_transcoded_for_hls: true)

      expect(@url_redirect.hls_playlist_or_smil_xml_path(@product_file)).to include "index.m3u8"
    end

    it "returns the HLS playlist path when the flag is stale but a completed HLS rendition exists" do
      create(:transcoded_video, streamable: @product_file, original_video_key: @product_file.s3_key,
                                transcoded_video_key: "attachments/2/original/chapter2/hls/index.m3u8",
                                is_hls: true, state: "completed")

      expect(@product_file.reload.is_transcoded_for_hls?).to be(false)
      expect(@url_redirect.hls_playlist_or_smil_xml_path(@product_file)).to include "index.m3u8"
    end

    it "returns the SMIL path when the file has no HLS rendition" do
      create(:transcoded_video, streamable: @product_file, original_video_key: @product_file.s3_key,
                                is_hls: false, state: "completed")

      expect(@url_redirect.hls_playlist_or_smil_xml_path(@product_file)).to include "stream.smil"
    end

    it "returns the SMIL path when the HLS rendition does not belong to this file's upload" do
      create(:transcoded_video, streamable: @product_file, original_video_key: "attachments/9/original/other.mp4",
                                transcoded_video_key: "attachments/9/original/other/hls/index.m3u8",
                                is_hls: true, state: "completed")

      expect(@url_redirect.hls_playlist_or_smil_xml_path(@product_file)).to include "stream.smil"
    end
  end

  describe "#html5_video_url_and_guid_for_product_file" do
    before do
      @multifile_product = create(:product)
      @file_1 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4")
      @multifile_product.product_files << @file_1
      @file_2 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/3/original/chapter3.mp4")
      @multifile_product.product_files << @file_2
      @multifile_url_redirect = create(:url_redirect, link: @multifile_product, purchase: nil)

      allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
    end

    it "returns the video URL and GUID for the file" do
      # The URL we compare against is a second signed URL for the same file, and the signature
      # covers the moment of signing: the credential scope and expiry are both derived from the
      # current time. Generating the expected URL and the actual one at two different instants
      # produces two different signatures whenever those instants land on opposite sides of a
      # second boundary, so both have to be signed at the same frozen time to be comparable.
      freeze_time do
        expected_video_url = @multifile_url_redirect.signed_video_url(@file_1)
        expected_guid = expected_video_url[described_class::GUID_GETTER_FROM_S3_URL_REGEX, 1]
        expected_video_url.sub!(expected_guid, described_class::FAKE_VIDEO_URL_GUID_FOR_OBFUSCATION)

        video_url, guid = @multifile_url_redirect.send(:html5_video_url_and_guid_for_product_file, @file_1)
        expect(video_url).to eq(expected_video_url)
        expect(guid).to eq(expected_guid)

        expected_video_url = @multifile_url_redirect.signed_video_url(@file_2)
        expected_guid = expected_video_url[described_class::GUID_GETTER_FROM_S3_URL_REGEX, 1]
        expected_video_url.sub!(expected_guid, described_class::FAKE_VIDEO_URL_GUID_FOR_OBFUSCATION)

        video_url, guid = @multifile_url_redirect.send(:html5_video_url_and_guid_for_product_file, @file_2)
        expect(video_url).to eq(expected_video_url)
        expect(guid).to eq(expected_guid)
      end
    end

    context "when the file's key is not under the attachments/<guid>/original layout" do
      let(:odd_file) { create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/i170probe/variant.mp4") }

      before { @multifile_product.product_files << odd_file }

      it "returns the signed URL unchanged with no guid" do
        freeze_time do
          video_url, guid = @multifile_url_redirect.send(:html5_video_url_and_guid_for_product_file, odd_file)
          expect(guid).to be_nil
          expect(video_url).to eq(@multifile_url_redirect.signed_video_url(odd_file))
        end
      end

      it "still builds the playlist for every video file" do
        playlist = @multifile_url_redirect.video_files_playlist(odd_file)[:playlist]
        expect(playlist.map { |video| video[:external_id] }).to contain_exactly(@file_1.external_id, @file_2.external_id, odd_file.external_id)
      end
    end
  end

  describe "#update_rental_expired" do
    it "updates purchase rental_expired if is_rental is set to false" do
      url_redirect = create(:url_redirect, is_rental: true)
      url_redirect.update!(is_rental: false)
      expect(url_redirect.purchase.rental_expired).to eq(nil)
    end
  end

  describe "#with_product_files" do
    it "returns the correct object when associated with an installment" do
      product = create(:product_with_files)
      purchase = create(:purchase, link: product)
      installment = create(:installment, link: product, installment_type: "product")
      installment.product_files << create(:product_file, link: nil, installment:)
      installment.save!
      url_redirect = create(:url_redirect, link: product, purchase:, installment:)
      expect(url_redirect.with_product_files).to eq installment
    end

    it "returns the correct object when associated with a product" do
      product = create(:product)
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)
      expect(url_redirect.with_product_files).to eq product
    end

    context "for a variant" do
      before do
        @product = create(:product_with_files)
        @variant = create(:variant, variant_category: create(:variant_category, link: @product))
        @variant.product_files << @product.product_files.first
        @purchase = create(:purchase, link: @variant.link, variant_attributes: [@variant])
        @url_redirect = create(:url_redirect, purchase: @purchase)
      end

      context "when the variant has no associated product files" do
        before do
          @variant.product_files = []
          @variant.save!
        end

        it "returns the variant" do
          expect(@url_redirect.with_product_files).to eq(@variant)
        end
      end

      it "returns the correct object" do
        expect(@url_redirect.with_product_files).to eq @variant
      end

      it "returns the correct object when associated with a variant that has been deleted" do
        @variant.mark_deleted!
        expect(@url_redirect.reload.with_product_files).to eq @variant
      end

      it "returns the object for the non-deleted variant if only some variants have been deleted" do
        @variant.mark_deleted!
        live_variant = create(:variant, variant_category: create(:variant_category, link: @product))
        @variant.product_files << @product.product_files.last
        @purchase.variant_attributes << live_variant

        expect(@url_redirect.reload.with_product_files).to eq live_variant
      end
    end
  end

  describe "#rich_content_json" do
    it "returns empty hash if there's no associated object" do
      url_redirect = create(:url_redirect)

      expect(url_redirect.rich_content_json).to eq([])
    end

    it "returns nil when associated with an installment" do
      product = create(:product_with_files)
      create(:product_rich_content, entity: product)
      purchase = create(:purchase, link: product)
      installment = create(:installment, link: product, installment_type: "product")
      installment.product_files << create(:product_file, link: nil, installment:)
      installment.save!
      url_redirect = create(:url_redirect, link: product, purchase:, installment:)

      expect(url_redirect.rich_content_json).to be_nil
    end

    context "when associated with a variant" do
      before do
        @product = create(:product_with_files)
        create(:rich_content, entity: @product, title: "Product-level page", description: [{ "type" => "paragraph", "content" => [{ "text" => "This is product-level rich content", "type" => "text" }] }])
        @variant = create(:variant, variant_category: create(:variant_category, link: @product), price_difference_cents: 100)
        @variant.product_files << @product.product_files.first
        create(:rich_content, entity: @variant, title: "Variant-level page", description: [{ "type" => "paragraph", "content" => [{ "text" => "This is variant-level rich content", "type" => "text" }] }])
        @purchase = create(:purchase, link: @variant.link, variant_attributes: [@variant])
        @url_redirect = create(:url_redirect, purchase: @purchase)
      end

      context "when associated product's `has_same_rich_content_for_all_variants` is set to true" do
        before do
          @product.update!(has_same_rich_content_for_all_variants: true)
        end

        it "returns the product-level rich content" do
          rich_content = @product.alive_rich_contents.first
          expect(@url_redirect.rich_content_json).to eq([{ id: rich_content.external_id, page_id: rich_content.external_id, variant_id: nil, title: "Product-level page", description: { type: "doc", content: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "This is product-level rich content" }] }] }, updated_at: rich_content.updated_at }])
        end
      end

      context "when associated product's `has_same_rich_content_for_all_variants` is set to false" do
        before do
          @product.update!(has_same_rich_content_for_all_variants: false)
        end

        it "returns the variant-level rich content" do
          rich_content = @variant.alive_rich_contents.first
          expect(@url_redirect.rich_content_json).to eq([{ id: rich_content.external_id, page_id: rich_content.external_id, variant_id: @variant.external_id, title: "Variant-level page", description: { type: "doc", content: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "This is variant-level rich content" }] }] }, updated_at: rich_content.updated_at }])
        end
      end

      it "serves the variant's own content when the variant's category is gone" do
        # Legacy variants can have variant_category_id NULL; Variant#link delegates to
        # the missing category and raises instead of yielding a product.
        variant_rich_content = @variant.alive_rich_contents.first
        @variant.update_column(:variant_category_id, nil)

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: variant_rich_content.external_id, page_id: variant_rich_content.external_id, variant_id: @variant.external_id, title: "Variant-level page", description: { type: "doc", content: variant_rich_content.description }, updated_at: variant_rich_content.updated_at }])
      end

      it "still serves the variant's own content when the variant and its category are gone" do
        variant_rich_content = @variant.alive_rich_contents.first
        @variant.update_columns(variant_category_id: nil, deleted_at: Time.current)

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: variant_rich_content.external_id, page_id: variant_rich_content.external_id, variant_id: @variant.external_id, title: "Variant-level page", description: { type: "doc", content: variant_rich_content.description }, updated_at: variant_rich_content.updated_at }])
      end

      it "serves the variant's file on the mobile delivery endpoint when the variant's category is gone" do
        @variant.update_column(:variant_category_id, nil)

        file_data = UrlRedirect.find(@url_redirect.id).product_json_data[:file_data]
        expect(file_data.map { _1[:id] }).to eq([@variant.product_files.first.external_id])
      end

      it "returns the rich content of the closest-priced alive variant when the purchase is associated with a deleted variant" do
        @product.alive_rich_contents.find_each(&:mark_deleted!)

        variant_category = create(:variant_category, link: @product)
        # @variant (100) is alive too; the deleted 60 is closest to variant1 (50), not the cheapest variant2 (30).
        old_variant = create(:variant, variant_category:, price_difference_cents: 60, product_files: @product.product_files)
        variant1 = create(:variant, variant_category:, price_difference_cents: 50, product_files: @product.product_files)
        variant2 = create(:variant, variant_category:, price_difference_cents: 30, product_files: @product.product_files)
        old_variant_rich_content = create(:rich_content, entity: old_variant, title: "Old variant page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        variant1_rich_content = create(:rich_content, entity: variant1, title: "Variant 1 page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        create(:rich_content, entity: variant2, title: "Variant 2 page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])

        @purchase.variant_attributes = [old_variant]

        expect(@url_redirect.rich_content_json).to eq([{ id: old_variant_rich_content.external_id, page_id: old_variant_rich_content.external_id, variant_id: old_variant.external_id, title: "Old variant page title", description: { type: "doc", content: old_variant_rich_content.description }, updated_at: old_variant_rich_content.updated_at }])

        old_variant.mark_deleted!
        old_variant.alive_rich_contents.find_each(&:mark_deleted!)

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: variant1_rich_content.external_id, page_id: variant1_rich_content.external_id, variant_id: variant1.external_id, title: "Variant 1 page title", description: { type: "doc", content: variant1_rich_content.description }, updated_at: variant1_rich_content.updated_at }])
      end

      it "breaks an equal-distance tie toward the cheaper alive variant when the purchase is associated with a deleted variant" do
        @product.alive_rich_contents.find_each(&:mark_deleted!)

        variant_category = create(:variant_category, link: @product)
        # @variant (100) is alive too. 50 and 90 are both 20 from the deleted 70; 10 is the cheapest.
        old_variant = create(:variant, variant_category:, price_difference_cents: 70, product_files: @product.product_files)
        pricier = create(:variant, variant_category:, price_difference_cents: 90, product_files: @product.product_files)
        cheaper = create(:variant, variant_category:, price_difference_cents: 50, product_files: @product.product_files)
        cheapest = create(:variant, variant_category:, price_difference_cents: 10, product_files: @product.product_files)
        create(:rich_content, entity: old_variant, title: "Old variant page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        create(:rich_content, entity: pricier, title: "Pricier page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        cheaper_rich_content = create(:rich_content, entity: cheaper, title: "Cheaper page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        create(:rich_content, entity: cheapest, title: "Cheapest page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])

        @purchase.variant_attributes = [old_variant]
        old_variant.mark_deleted!
        old_variant.alive_rich_contents.find_each(&:mark_deleted!)

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: cheaper_rich_content.external_id, page_id: cheaper_rich_content.external_id, variant_id: cheaper.external_id, title: "Cheaper page title", description: { type: "doc", content: cheaper_rich_content.description }, updated_at: cheaper_rich_content.updated_at }])
      end

      it "breaks an exact price tie toward the lower id when the purchase is associated with a deleted variant" do
        @product.alive_rich_contents.find_each(&:mark_deleted!)

        variant_category = create(:variant_category, link: @product)
        old_variant = create(:variant, variant_category:, price_difference_cents: 70, product_files: @product.product_files)
        lower_id = create(:variant, variant_category:, price_difference_cents: 50, product_files: @product.product_files)
        higher_id = create(:variant, variant_category:, price_difference_cents: 50, product_files: @product.product_files)
        # MySQL usually returns equal prices in id order, which would hide a missing tie-break.
        allow_any_instance_of(Link).to receive(:alive_variants).and_wrap_original { |original| original.call.order(id: :desc) }
        lower_id_rich_content = create(:rich_content, entity: lower_id, title: "Lower id page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        create(:rich_content, entity: higher_id, title: "Higher id page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])

        @purchase.variant_attributes = [old_variant]
        old_variant.mark_deleted!

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: lower_id_rich_content.external_id, page_id: lower_id_rich_content.external_id, variant_id: lower_id.external_id, title: "Lower id page title", description: { type: "doc", content: lower_id_rich_content.description }, updated_at: lower_id_rich_content.updated_at }])
      end

      it "returns the product-level rich content when the purchase is associated with a deleted variant and there are no other variants" do
        old_variant_rich_content = @variant.alive_rich_contents.first
        expect(@url_redirect.rich_content_json).to eq([{ id: old_variant_rich_content.external_id, page_id: old_variant_rich_content.external_id, variant_id: @variant.external_id, title: "Variant-level page", description: { type: "doc", content: old_variant_rich_content.description }, updated_at: old_variant_rich_content.updated_at }])

        @variant.mark_deleted!
        @variant.alive_rich_contents.find_each(&:mark_deleted!)

        product_level_rich_content = @product.alive_rich_contents.first
        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: product_level_rich_content.external_id, page_id: product_level_rich_content.external_id, variant_id: nil, title: "Product-level page", description: { type: "doc", content: product_level_rich_content.description }, updated_at: product_level_rich_content.updated_at }])
      end

      it "ignores an empty product-level placeholder page and returns the variant's rich content for a variant-less purchase" do
        # Regression for gumroad-private#1230: an editor bug left an alive but
        # empty product-level page (a single blank paragraph). For purchases
        # without variant_attributes, that placeholder made the product look
        # content-bearing, so buyers saw one blank page instead of the real
        # variant content.
        @product.alive_rich_contents.find_each(&:mark_deleted!)
        create(:product_rich_content, entity: @product, description: [{ "type" => "paragraph" }])
        variant_rich_content = @variant.alive_rich_contents.first
        @purchase.variant_attributes = []

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq([{ id: variant_rich_content.external_id, page_id: variant_rich_content.external_id, variant_id: @variant.external_id, title: "Variant-level page", description: { type: "doc", content: variant_rich_content.description }, updated_at: variant_rich_content.updated_at }])
      end

      it "serves the hidden variant rich content when the shared-content flag is on but the product level is blank" do
        # The July 21, 2026 state (gumroad-private#1230): support restored the
        # per-version pages while has_same_rich_content_for_all_variants stayed
        # on, and the product level held only a blank placeholder. The flag
        # made the (blank) product level the content provider, so buyers —
        # like the editor — saw nothing while the real pages sat hidden on the
        # variants.
        @product.alive_rich_contents.find_each(&:mark_deleted!)
        create(:product_rich_content, entity: @product, description: [{ "type" => "paragraph" }])
        @product.update!(has_same_rich_content_for_all_variants: true)
        variant_rich_content = @variant.alive_rich_contents.first
        expected_json = [{ id: variant_rich_content.external_id, page_id: variant_rich_content.external_id, variant_id: @variant.external_id, title: "Variant-level page", description: { type: "doc", content: variant_rich_content.description }, updated_at: variant_rich_content.updated_at }]

        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq(expected_json)

        # A purchase without variant attribution falls through to the
        # content-bearing variant the same way.
        @purchase.variant_attributes = []
        expect(UrlRedirect.find(@url_redirect.id).rich_content_json).to eq(expected_json)
      end
    end

    context "when associated with a product" do
      before do
        @product = create(:product_with_files)
        @rich_content = create(:product_rich_content, entity: @product, title: "Page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        @purchase = create(:purchase, link: @product)
        @url_redirect = create(:url_redirect, purchase: @purchase)
      end

      it "returns product-level rich content" do
        expect(@url_redirect.rich_content_json).to eq([{ id: @rich_content.external_id, page_id: @rich_content.external_id, variant_id: nil, title: "Page title", description: { type: "doc", content: @rich_content.description }, updated_at: @rich_content.updated_at }])
      end

      it "returns the rich content of the cheapest variant when the purchase is associated with the product but there are variants" do
        variant_category = create(:variant_category, link: @product)
        variant1 = create(:variant, variant_category:, price_difference_cents: 100, product_files: @product.product_files)
        variant2 = create(:variant, variant_category:, price_difference_cents: 50, product_files: @product.product_files)
        create(:rich_content, entity: variant1, title: "Variant 1 page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])
        variant2_rich_content = create(:rich_content, entity: variant2, title: "Variant 2 page title", description: [{ "type" => "paragraph", "content" => [{ "text" => "Lorem ipsum", "type" => "text" }] }])

        # On adding a variant, the product-level rich content gets deleted automatically
        @product.alive_rich_contents.find_each(&:mark_deleted!)

        expect(@url_redirect.rich_content_json).to eq([{ id: variant2_rich_content.external_id, page_id: variant2_rich_content.external_id, variant_id: variant2.external_id, title: "Variant 2 page title", description: { type: "doc", content: variant2_rich_content.description }, updated_at: variant2_rich_content.updated_at }])
      end
    end

    context "when associated with a completed commission", :vcr do
      let(:commission) { create(:commission, status: Commission::STATUS_COMPLETED) }

      before do
        commission.files.attach(file_fixture("smilie.png"))
        commission.files.attach(file_fixture("test.pdf"))
        commission.deposit_purchase.create_url_redirect!
      end

      it "includes commission files in the rich content json" do
        rich_content_json = commission.deposit_purchase.url_redirect.rich_content_json

        expect(rich_content_json).to eq(
          [
            {
              id: "",
              page_id: "",
              title: "Downloads",
              variant_id: nil,
              description: {
                type: "doc",
                content: [
                  {
                    type: "fileEmbed",
                    attrs: {
                      id: commission.files.first.signed_id,
                    }
                  },
                  {
                    type: "fileEmbed",
                    attrs: {
                      id: commission.files.second.signed_id,
                    }
                  }
                ]
              },
              updated_at: commission.reload.updated_at,
            }
          ]
        )
      end

      context "when the commission is not completed" do
        before { commission.update(status: Commission::STATUS_IN_PROGRESS) }

        it "does not include commission files" do
          rich_content_json = commission.deposit_purchase.url_redirect.rich_content_json

          expect(rich_content_json).to eq([])
        end
      end
    end
  end

  describe "#has_embedded_posts?" do
    context "when associated with a product" do
      let(:product) { create(:product) }
      let(:purchase) { create(:purchase, link: product) }
      let(:url_redirect) { create(:url_redirect, purchase:) }

      it "returns true if the product has rich content with embedded posts" do
        create(:rich_content, entity: product, description: [{ "type" => "posts" }])

        expect(url_redirect.has_embedded_posts?).to be(true)
      end

      it "returns false if the product has rich content without embedded posts" do
        create(:rich_content, entity: product, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] }])

        expect(url_redirect.has_embedded_posts?).to be(false)
      end

      it "returns false if the product has no rich content" do
        expect(url_redirect.has_embedded_posts?).to be(false)
      end
    end

    context "when associated with a variant" do
      let(:product) { create(:product) }
      let(:variant) { create(:variant, variant_category: create(:variant_category, link: product)) }
      let(:purchase) { create(:purchase, link: product, variant_attributes: [variant]) }
      let(:url_redirect) { create(:url_redirect, purchase:) }

      it "returns true if the variant has rich content with embedded posts" do
        create(:rich_content, entity: variant, description: [{ "type" => "posts" }])

        expect(url_redirect.has_embedded_posts?).to be(true)
      end

      it "returns false if the variant has rich content without embedded posts" do
        create(:rich_content, entity: variant, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] }])

        expect(url_redirect.has_embedded_posts?).to be(false)
      end

      it "returns false if the variant has no rich content" do
        expect(url_redirect.has_embedded_posts?).to be(false)
      end

      it "returns true if the corresponding product's `has_same_rich_content_for_all_variants` is set to true and it has rich content with embedded posts" do
        product.update!(has_same_rich_content_for_all_variants: true)
        create(:rich_content, entity: product, description: [{ "type" => "posts" }])
        create(:rich_content, entity: variant, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] }])

        expect(url_redirect.has_embedded_posts?).to be(true)
      end
    end
  end

  describe "#alive_product_files" do
    describe "for installment" do
      before do
        @product = create(:product_with_files, files_count: 3)
        purchase = create(:purchase, link: @product)
        @installment = create(:installment, link: @product, installment_type: "product")
        @url_redirect = create(:url_redirect, link: @product, purchase:, installment: @installment)
      end

      it "returns the installment files if the installment has files" do
        post_file = create(:product_file, link: nil, installment: @installment)
        @installment.product_files << post_file

        expect(@url_redirect.reload.alive_product_files).to eq [post_file]
      end

      it "returns all product files if the installment has no files" do
        expect(@url_redirect.alive_product_files).to match_array @product.product_files
        expect(@url_redirect.alive_product_files.size).to eq 3
      end
    end

    describe "for purchase" do
      before do
        @product = create(:product)
        @product_file2 = create(:product_file, link: @product, position: 1)
        @product_file1 = create(:product_file, link: @product, position: 3)
        @product_file4 = create(:product_file, link: @product, position: 2)
        @product_file3 = create(:product_file, link: @product, position: 0)
        @product.product_files = [@product_file1, @product_file2, @product_file3, @product_file4]
        category_1 = create(:variant_category, link: @product, title: "Format")
        @category_1_option_a = create(:variant, variant_category: category_1, name: "mp3")
        @category_1_option_b = create(:variant, variant_category: category_1, name: "m4a")

        category_2 = @product.variant_categories.create(title: "Version")
        @category_2_option_a = create(:variant, variant_category: category_2, name: "Basic")
        @category_2_option_b = create(:variant, variant_category: category_2, name: "Extended cut", price_difference_cents: 50)

        @purchase = build(:purchase, link: @product)

        @category_1_option_a.product_files = [@product_file1, @product_file4, @product_file2]
        @category_2_option_b.product_files = [@product_file4]
        @purchase.variant_attributes = [@category_1_option_a]

        @url_redirect = create(:url_redirect, link: @product, purchase: @purchase)
        create(:product_rich_content, entity: @product, description: [
                 { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file1.external_id, "uid" => SecureRandom.uuid } },
                 { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "World" }] },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file2.external_id, "uid" => SecureRandom.uuid } },
                 { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Lorem ipsum" }] },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file3.external_id, "uid" => SecureRandom.uuid } },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file4.external_id, "uid" => SecureRandom.uuid } },
               ])
        create(:rich_content, entity: @category_1_option_a, description: [
                 { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "This is variant-level rich content" }] },
                 { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "World" }] },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file1.external_id, "uid" => SecureRandom.uuid } },
                 { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Lorem ipsum" }] },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file2.external_id, "uid" => SecureRandom.uuid } },
                 { "type" => "fileEmbed", "attrs" => { "id" => @product_file4.external_id, "uid" => SecureRandom.uuid } },
               ])
      end

      context "when `has_same_rich_content_for_all_variants` flag is set to true" do
        before do
          @product.update!(has_same_rich_content_for_all_variants: true)
        end

        it "returns product-level product files in the order they appear in the product-level rich content" do
          expect(@url_redirect.alive_product_files.size).to eq(4)
          expect(@url_redirect.alive_product_files).to match_array(@product.product_files)
          expect(@url_redirect.alive_product_files).to eq([@product_file1, @product_file2, @product_file3, @product_file4])
        end
      end

      context "when `has_same_rich_content_for_all_variants` flag is set to false" do
        before do
          @product.update!(has_same_rich_content_for_all_variants: false)
        end

        it "returns purchased variant-level product files in the order they appear in the variant-level rich content" do
          expect(@url_redirect.alive_product_files).to eq([@product_file1, @product_file2, @product_file4])
        end

        context "when the purchased variant is deleted" do
          before do
            @category_1_option_a.mark_deleted!
          end

          it "returns the product-level product files in the order they appear in the product-level rich content" do
            expect(@url_redirect.alive_product_files).to eq([@product_file1, @product_file2, @product_file3, @product_file4])
          end
        end

        context "when the variant HABTM is a superset of its rich content embeds" do
          before do
            @category_1_option_a.product_files = [@product_file1, @product_file2, @product_file3, @product_file4]
            @category_1_option_a.alive_rich_contents.first.update!(description: [
                                                                     { "type" => "fileEmbed", "attrs" => { "id" => @product_file1.external_id, "uid" => SecureRandom.uuid } },
                                                                     { "type" => "fileEmbed", "attrs" => { "id" => @product_file2.external_id, "uid" => SecureRandom.uuid } },
                                                                   ])
            @url_redirect.instance_variable_set(:@cached_alive_product_files, nil)
          end

          it "intersects the HABTM with the rich content embeds to avoid over-delivering files" do
            expect(@url_redirect.alive_product_files).to eq([@product_file1, @product_file2])
          end
        end
      end

      context "when the purchase does not have variants" do
        before do
          @purchase.variant_attributes = []
        end

        it "returns product-level product files in the order they appear in the product-level rich content" do
          url_redirect = create(:url_redirect, link: @product, purchase: @purchase)
          expect(url_redirect.alive_product_files).to match_array @product.product_files
          expect(@url_redirect.alive_product_files).to eq([@product_file1, @product_file2, @product_file3, @product_file4])
        end
      end
    end
  end

  describe "#enqueue_job_to_regenerate_deleted_stamped_pdfs" do
    it "enqueues StampPdfForPurchaseJob only for missing deleted stamped pdfs" do
      url_redirect = create(:url_redirect)
      product_file = create(:pdf_product_file, link: url_redirect.link, pdf_stamp_enabled: true)

      url_redirect.enqueue_job_to_regenerate_deleted_stamped_pdfs
      expect(StampPdfForPurchaseJob.jobs).to be_empty

      stamped_pdf = create(:stamped_pdf, url_redirect:, product_file:)
      url_redirect.enqueue_job_to_regenerate_deleted_stamped_pdfs
      expect(StampPdfForPurchaseJob.jobs).to be_empty

      stamped_pdf.mark_deleted!
      url_redirect.enqueue_job_to_regenerate_deleted_stamped_pdfs
      expect(StampPdfForPurchaseJob).to have_enqueued_sidekiq_job(url_redirect.purchase_id)
    end
  end

  describe "#missing_stamped_pdf?" do
    it "returns true when no alive stamped pdf exists for the file" do
      url_redirect = create(:url_redirect)
      product_file = create(:pdf_product_file, link: url_redirect.link, pdf_stamp_enabled: true)

      expect(url_redirect.missing_stamped_pdf?(product_file)).to be(true)
    end

    it "returns false when an alive stamped pdf exists for the file" do
      url_redirect = create(:url_redirect)
      product_file = create(:pdf_product_file, link: url_redirect.link, pdf_stamp_enabled: true)
      create(:stamped_pdf, url_redirect:, product_file:)

      expect(url_redirect.missing_stamped_pdf?(product_file)).to be(false)
    end
  end

  describe "#update_transcoded_videos_last_accessed_at", :freeze_time do
    it "sets last_accessed_at to now" do
      product_file = create(:streamable_video)
      transcoded_video = create(:transcoded_video, streamable: product_file, last_accessed_at: 5.days.ago)
      url_redirect = create(:url_redirect, link: product_file.link)

      url_redirect.update_transcoded_videos_last_accessed_at
      expect(transcoded_video.reload.last_accessed_at).to eq(Time.current)
    end
  end

  describe "#enqueue_job_to_regenerate_deleted_transcoded_videos" do
    it "enqueues a job for the deleted transcoded videos" do
      product_file = create(:streamable_video, :analyze)
      create(:transcoded_video, streamable: product_file, state: "completed", deleted_at: Time.current)
      url_redirect = create(:url_redirect, link: product_file.link)

      url_redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
      expect(TranscodeVideoForStreamingWorker)
        .to have_enqueued_sidekiq_job(product_file.id, product_file.class.name)
    end

    it "doesn't enqueue a job when nothing is missing" do
      product_file = create(:streamable_video, :analyze)
      create(:transcoded_video, streamable: product_file)
      url_redirect = create(:url_redirect, link: product_file.link)

      url_redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
      expect(TranscodeVideoForStreamingWorker.jobs).to be_empty
    end
  end

  describe ".preload_alive_product_files!" do
    def embed(file) = { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }

    def redirect_for(purchase)
      create(:url_redirect, link: purchase.link, purchase:)
    end

    let(:buyer) { create(:user) }

    # One purchase for each branch of #alive_product_files.
    def create_redirects
      plain = create(:product)
      create(:product_file, link: plain, position: 2)
      create(:product_file, link: plain, position: 1)
      create(:product_file, link: plain, deleted_at: Time.current)

      rich = create(:product)
      rich_files = Array.new(3) { |i| create(:product_file, link: rich, position: i) }
      create(:product_rich_content, entity: rich, description: [embed(rich_files[2]), embed(rich_files[0])])

      with_variant = create(:product)
      category = create(:variant_category, link: with_variant)
      variant = create(:variant, variant_category: category, product_files: [create(:product_file, link: with_variant, position: 1), create(:product_file, link: with_variant, position: 0)])
      other_variant = create(:variant, variant_category: category)

      fileless = create(:product)

      [
        redirect_for(create(:purchase, purchaser: buyer, link: plain)),
        redirect_for(create(:purchase, purchaser: buyer, link: rich)),
        redirect_for(create(:purchase, purchaser: buyer, link: with_variant, variant_attributes: [variant])),
        redirect_for(create(:purchase, purchaser: buyer, link: with_variant, variant_attributes: [other_variant])),
        redirect_for(create(:purchase, purchaser: buyer, link: fileless))
      ]
    end

    let!(:redirects) { create_redirects }

    def reloaded
      UrlRedirect.where(id: redirects.map(&:id)).order(:id).includes(:purchase).to_a
    end

    it "caches the same files, in the same order, that #alive_product_files finds on its own" do
      expected = reloaded.map { |ur| ur.alive_product_files.map(&:id) }
      expect(expected.map(&:size)).to eq([2, 2, 2, 0, 0])

      preloaded = reloaded
      described_class.preload_alive_product_files!(preloaded)

      expect(preloaded.map { |ur| ur.alive_product_files.map(&:id) }).to eq(expected)
    end

    it "serializes the same file data" do
      expected = reloaded.map(&:product_file_json_data_for_mobile)

      preloaded = reloaded
      described_class.preload_alive_product_files!(preloaded)

      expect(preloaded.map(&:product_file_json_data_for_mobile)).to eq(expected)
    end

    it "runs a bounded number of queries however many redirects there are" do
      count_queries = lambda do |records|
        count = 0
        counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].to_s.match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/) }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          described_class.preload_alive_product_files!(records)
          records.each(&:alive_product_files)
        end
        count
      end

      one_set = count_queries.call(reloaded)
      create_redirects
      create_redirects
      three_sets = count_queries.call(UrlRedirect.where(purchase_id: buyer.purchases.select(:id)).includes(:purchase).to_a)

      expect(three_sets).to be <= one_set + 2
      expect(one_set).to be < 20
    end

    # A physical product's purchase carries the product's default Sku in
    # variant_attributes, and a Sku has no variant_category association. The preload
    # has to survive that row: it used to raise AssociationNotFoundError and fail the
    # whole mobile library page.
    it "serializes a page whose purchase carries a Sku instead of a Variant" do
      with_sku = create(:product)
      create(:product_file, link: with_sku, position: 0)
      sku = create(:sku, link: with_sku)
      expect(sku).to be_a(Sku)
      sku_redirect = redirect_for(create(:purchase, purchaser: buyer, link: with_sku, variant_attributes: [sku]))

      expected = [UrlRedirect.find(sku_redirect.id)].first.product_file_json_data_for_mobile
      preloaded = [UrlRedirect.find(sku_redirect.id)]

      expect { described_class.preload_alive_product_files!(preloaded) }.not_to raise_error
      expect(preloaded.first.product_file_json_data_for_mobile).to eq(expected)
    end

    it "leaves redirects of installments to the per-instance path" do
      installment = create(:installment)
      redirect = create(:url_redirect, installment:, purchase: create(:purchase, purchaser: buyer))
      described_class.preload_alive_product_files!([redirect])

      expect(redirect.instance_variable_get(:@cached_alive_product_files)).to be_nil
    end
  end

  describe ".preload_download_grants!" do
    let(:buyer) { create(:user) }

    def redirect_with_stream_only_file(granted:)
      product = create(:product)
      file = create(:streamable_video, stream_only: true, link: product)
      redirect = create(:url_redirect, link: product, purchase: create(:purchase, purchaser: buyer, link: product))
      create(:product_file_download_grant, url_redirect: redirect, product_file: file) if granted
      [redirect, file]
    end

    def count_grant_queries(&block)
      queries = []
      counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].to_s.include?("product_file_download_grants") }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
      queries.size
    end

    it "answers the same for granted, ungranted and grant-less redirects as the per-instance lookup" do
      granted_redirect, granted_file = redirect_with_stream_only_file(granted: true)
      ungranted_redirect, ungranted_file = redirect_with_stream_only_file(granted: false)

      preloaded = UrlRedirect.where(id: [granted_redirect.id, ungranted_redirect.id]).order(:id).to_a
      described_class.preload_download_grants!(preloaded)

      expect(preloaded.map { |ur| ur.is_file_downloadable?(granted_file) }).to eq(
        [granted_redirect, ungranted_redirect].map { |ur| UrlRedirect.find(ur.id).is_file_downloadable?(granted_file) }
      )
      expect(preloaded.first.download_granted_for?(granted_file)).to eq(true)
      expect(preloaded.first.download_granted_for?(ungranted_file)).to eq(false)
      expect(preloaded.last.download_granted_for?(granted_file)).to eq(false)
    end

    it "runs one query for the whole page and none per redirect afterwards" do
      granted_redirect, granted_file = redirect_with_stream_only_file(granted: true)
      one_set = UrlRedirect.where(id: granted_redirect.id).to_a

      query_count = count_grant_queries do
        described_class.preload_download_grants!(one_set)
        one_set.each { |ur| ur.is_file_downloadable?(granted_file) }
      end
      expect(query_count).to eq(1)

      2.times { redirect_with_stream_only_file(granted: true) }
      1.times { redirect_with_stream_only_file(granted: false) }
      three_sets = UrlRedirect.where(purchase_id: buyer.purchases.select(:id)).to_a

      three_set_queries = count_grant_queries do
        described_class.preload_download_grants!(three_sets)
        three_sets.each { |ur| ur.alive_product_files.each { |f| ur.is_file_downloadable?(f) } }
      end

      expect(three_sets.size).to eq(4)
      expect(three_set_queries).to eq(1)
    end
  end

  describe "casting" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:video) { create(:streamable_video, link: product) }
    let(:purchase) { create(:purchase, link: product) }
    let(:url_redirect) { create(:url_redirect, link: product, purchase:) }

    describe "#video_casting_enabled?" do
      it "follows the flag on the seller" do
        expect(url_redirect.video_casting_enabled?).to eq(false)

        Feature.activate_user(:video_casting, seller)

        expect(url_redirect.video_casting_enabled?).to eq(true)
      end
    end

    describe ".find_by_cast_token" do
      it "still finds the url redirect late in a long film with pauses" do
        token = url_redirect.cast_token

        travel_to(5.hours.from_now) do
          expect(described_class.find_by_cast_token(token)).to eq(url_redirect)
        end
      end

      it "finds the url redirect until the token expires" do
        token = url_redirect.cast_token

        expect(described_class.find_by_cast_token(token)).to eq(url_redirect)
        travel_to((UrlRedirect::CAST_TOKEN_VALID_FOR + 1.minute).from_now) do
          expect(described_class.find_by_cast_token(token)).to be_nil
        end
      end

      it "does not take the url redirect's own token or a token of another scope" do
        expect(described_class.find_by_cast_token(url_redirect.token)).to be_nil
        expect(described_class.find_by_cast_token(url_redirect.secure_external_id(scope: "other", expires_at: 1.hour.from_now))).to be_nil
      end
    end

    describe "#cast_source_for" do
      it "answers the cast playlist for a video with an HLS rendition" do
        video.update!(is_transcoded_for_hls: true)

        source = url_redirect.cast_source_for(video)

        expect(source[:content_type]).to eq("application/x-mpegurl")
        expect(source[:url]).to start_with("#{PROTOCOL}://#{DOMAIN}/cast/")
        expect(source[:url]).to end_with("/#{video.external_id}/index.m3u8")
      end

      it "answers the signed file URL for a video with no HLS rendition" do
        source = url_redirect.cast_source_for(video)

        expect(source).to eq(url: url_redirect.signed_location_for_file(video), content_type: "video/mp4")
      end
    end

    describe "#access_ended?" do
      it "is false for a purchase in good standing" do
        expect(url_redirect.access_ended?).to eq(false)
      end

      it "is true after a refund, an open chargeback, or revoked access" do
        expect(url_redirect.tap { purchase.update!(stripe_refunded: true) }.access_ended?).to eq(true)
        purchase.update!(stripe_refunded: false, chargeback_date: Time.current)
        expect(url_redirect.access_ended?).to eq(true)
        purchase.update!(chargeback_reversed: true)
        expect(url_redirect.access_ended?).to eq(false)
        purchase.update!(is_access_revoked: true)
        expect(url_redirect.access_ended?).to eq(true)
      end

      it "is true for an expired rental" do
        purchase.update!(is_rental: true)
        purchase.update!(rental_expired: true)

        expect(url_redirect.access_ended?).to eq(true)
      end

      context "for a product included in a bundle" do
        let(:buyer) { create(:user) }
        let(:bundle) { create(:product, :bundle, :with_installment_plan) }
        let(:bundle_purchase) { create(:installment_plan_purchase, link: bundle, purchaser: buyer, email: buyer.email) }
        let(:plan) { bundle_purchase.subscription }

        before { bundle_purchase.create_artifacts_and_send_receipt! }

        def included_access_ended = Purchase.find(bundle_purchase.id).product_purchases.map { _1.url_redirect.access_ended? }.uniq

        it "follows the bundle's installment plan when it fails and when it restarts" do
          expect(included_access_ended).to eq([false])
          plan.unsubscribe_and_fail!
          expect(included_access_ended).to eq([true])
          plan.resubscribe!
          expect(included_access_ended).to eq([false])
        end

        it "leaves the files out of the mobile JSON only while the plan is failed" do
          json = -> { Purchase.find(bundle_purchase.id).product_purchases.first.url_redirect.product_json_data }
          expect(json.call).to have_key(:file_data)
          plan.unsubscribe_and_fail!
          expect(json.call).not_to have_key(:file_data)
          plan.resubscribe!
          expect(json.call).to have_key(:file_data)
        end

        it "stays false for good once the plan is paid in full" do
          create_list(:purchase, plan.remaining_charges_count, link: bundle, subscription: plan, purchaser: buyer)
          plan.end_subscription!
          expect(included_access_ended).to eq([false])
        end

        it "stays false when a plan paid in full is cancelled before it ends" do
          create_list(:purchase, plan.remaining_charges_count, link: bundle, subscription: plan, purchaser: buyer)
          plan.cancel_effective_immediately!
          expect(included_access_ended).to eq([false])
        end

        it "leaves a separate purchase of the same product open when the plan fails" do
          separate = create(:purchase, link: bundle.bundle_products.first.product, purchaser: buyer, email: buyer.email)
          separate.create_url_redirect!
          plan.unsubscribe_and_fail!
          expect(separate.url_redirect.access_ended?).to eq(false)
        end

        it "is false for a bundle bought outright" do
          outright = create(:purchase, link: bundle)
          outright.create_artifacts_and_send_receipt!
          expect(outright.product_purchases.map { _1.url_redirect.access_ended? }).to eq([false, false])
        end
      end

      it "is false with no purchase" do
        expect(create(:url_redirect, link: product, purchase: nil).access_ended?).to eq(false)
      end
    end
  end
end
