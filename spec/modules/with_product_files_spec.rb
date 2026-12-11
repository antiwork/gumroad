# frozen_string_literal: true

require "spec_helper"

describe WithProductFiles do
  describe "associations" do
    context "has many `product_folders`" do
      it "does not return deleted folders" do
        product = create(:product)
        folder_1 = create(:product_folder, link: product)
        create(:product_folder, link: product)
        expect do
          folder_1.mark_deleted!
        end.to change { product.product_folders.count }.by(-1)
      end
    end
  end

  describe "#needs_updated_entity_archive?" do
    it "returns false when irrelevant changes are made to a product's rich content" do
      product_file1 = create(:product_file, display_name: "First file")
      product = create(:product, product_files: [product_file1])

      page1 = create(:rich_content, entity: product, title: "Page 1", description: [
                       { "type" => "fileEmbed", "attrs" => { "id" => product_file1.external_id, "uid" => SecureRandom.uuid } },
                     ])

      archive = product.product_files_archives.create!(product_files: product.product_files)
      archive.mark_in_progress!
      archive.mark_ready!

      expect(product.needs_updated_entity_archive?).to eq(false)

      page1.description << { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Irrelevant change" }] }
      page1.save!

      expect(product.needs_updated_entity_archive?).to eq(false)
    end

    it "returns false when the product contains only stream-only files" do
      product = create(:product, product_files: [create(:streamable_video, stream_only: true), create(:streamable_video, stream_only: true)])

      expect(product.needs_updated_entity_archive?).to eq(false)
    end

    it "returns false when the product contains stampable PDFs" do
      product = create(:product, product_files: [create(:product_file), create(:readable_document, pdf_stamp_enabled: true)])

      expect(product.needs_updated_entity_archive?).to eq(false)
    end

    it "returns true when an entity archive has not been created yet" do
      product_file1 = create(:product_file, display_name: "First file")
      product = create(:product, product_files: [product_file1])

      create(:rich_content, entity: product, title: "Page 1", description: [
               { "type" => "fileEmbed", "attrs" => { "id" => product_file1.external_id, "uid" => SecureRandom.uuid } },
             ])

      expect(product.needs_updated_entity_archive?).to eq(true)
    end

    it "returns true when relevant changes have been made to an entity's rich content" do
      file1 = create(:product_file, display_name: "First file")
      file2 = create(:product_file, display_name: "Second file")
      product = create(:product, product_files: [file1, file2])

      description = [
        { "type" => "fileEmbedGroup", "attrs" => { "name" => "folder 1", "uid" => SecureRandom.uuid }, "content" => [
          { "type" => "fileEmbed", "attrs" => { "id" => file1.external_id, "uid" => SecureRandom.uuid } },
          { "type" => "fileEmbed", "attrs" => { "id" => file2.external_id, "uid" => SecureRandom.uuid } },
        ] }]
      page1 = create(:rich_content, entity: product, title: "Page 1", description:)

      expect(product.needs_updated_entity_archive?).to eq(true)

      archive = product.product_files_archives.create!(product_files: product.product_files)
      archive.mark_in_progress!
      archive.mark_ready!

      page1.description.first["attrs"]["name"] = "New folder name!"
      page1.save!

      expect(Link.find(product.id).needs_updated_entity_archive?).to eq(true)
    end
  end

  describe "#map_rich_content_files_and_folders" do
    context "when there is no rich content provider" do
      it "returns an empty hash" do
        entity = create(:installment)
        entity.product_files = [create(:product_file, link: nil, installment: entity), create(:product_file, link: nil, installment: entity)]

        expect(entity.map_rich_content_files_and_folders).to eq({})
      end
    end

    context "when the rich content has no files" do
      it "returns an empty hash" do
        product = create(:product)

        expect(product.map_rich_content_files_and_folders).to eq({})
      end
    end

    context "when the rich content has files" do
      context "when the rich content has only one untitled default page" do
        it "does not include the fallback page title in the mapping" do
          product_file1 = create(:product_file, display_name: "First file")
          product_file2 = create(:product_file, display_name: "Second file")
          product = create(:product)
          product.product_files = [product_file1, product_file2]
          product.save!
          page1 = create(:rich_content, entity: product, description: [
                           { "type" => "fileEmbed", "attrs" => { "id" => product_file1.external_id, "uid" => SecureRandom.uuid } },
                           { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "This is a paragraph" }] },
                           { "type" => "fileEmbed", "attrs" => { "id" => product_file2.external_id, "uid" => SecureRandom.uuid } }
                         ])

          expect(product.map_rich_content_files_and_folders).to eq(
            product_file1.id => { page_id: page1.external_id,
                                  page_title: page1.title.presence,
                                  folder_id: nil,
                                  folder_name: nil,
                                  file_id: product_file1.external_id,
                                  file_name: product_file1.name_displayable },
            product_file2.id => { page_id: page1.external_id,
                                  page_title: page1.title.presence,
                                  folder_id: nil,
                                  folder_name: nil,
                                  file_id: product_file2.external_id,
                                  file_name: product_file2.name_displayable }
          )
        end
      end

      context "when the rich content has multiple pages" do
        it "includes the custom page titles as well as the incremented untitled page titles in the mapping" do
          product_file1 = create(:product_file, display_name: "First file")
          product_file2 = create(:product_file, display_name: "Second file")
          product_file3 = create(:product_file, display_name: "Third file")
          product = create(:product)
          product.product_files = [product_file1, product_file2, product_file3]
          product.save!
          page1 = create(:rich_content, entity: product, description: [
                           { "type" => "fileEmbed", "attrs" => { "id" => product_file1.external_id, "uid" => SecureRandom.uuid } },
                         ])
          page2 = create(:rich_content, entity: product, title: "Page 2", description: [
                           { "type" => "fileEmbed", "attrs" => { "id" => product_file2.external_id, "uid" => SecureRandom.uuid } },
                         ])
          page3 = create(:rich_content, entity: product, description: [
                           { "type" => "fileEmbed", "attrs" => { "id" => product_file3.external_id, "uid" => SecureRandom.uuid } },
                         ])

          page1.title = "Untitled 1"
          page3.title = "Untitled 2"
          expect(product.map_rich_content_files_and_folders).to eq(
            product_file1.id => { page_id: page1.external_id,
                                  page_title: page1.title.presence,
                                  folder_id: nil,
                                  folder_name: nil,
                                  file_id: product_file1.external_id,
                                  file_name: product_file1.name_displayable },
            product_file2.id => { page_id: page2.external_id,
                                  page_title: page2.title.presence,
                                  folder_id: nil,
                                  folder_name: nil,
                                  file_id: product_file2.external_id,
                                  file_name: product_file2.name_displayable },
            product_file3.id => { page_id: page3.external_id,
                                  page_title: page3.title.presence,
                                  folder_id: nil,
                                  folder_name: nil,
                                  file_id: product_file3.external_id,
                                  file_name: product_file3.name_displayable }
          )
        end
      end

      context "when the rich content has file groups" do
        it "includes the custom folder names as well as the incremented untitled folder names in the mapping" do
          product_file1 = create(:product_file, display_name: "First file")
          product_file2 = create(:product_file, display_name: "Second file")
          product_file3 = create(:product_file, display_name: "Third file")
          product_file4 = create(:product_file, display_name: "Fourth file")
          product_file5 = create(:product_file, display_name: "Fifth file")
          product = create(:product)
          product.product_files = [product_file1, product_file2, product_file3, product_file4, product_file5]
          product.save!
          page2_folder1 = { "name" => "", "uid" => SecureRandom.uuid }
          page2_folder2 = { "name" => "", "uid" => SecureRandom.uuid }
          page3_folder1 = { "name" => "Folder 3", "uid" => SecureRandom.uuid }
          page1 = create(:rich_content, entity: product, title: "Page 1", description: [
                           { "type" => "fileEmbed", "attrs" => { "id" => product_file1.external_id, "uid" => SecureRandom.uuid } },
                         ])
          page2 = create(:rich_content, entity: product, title: "Page 2", description: [
                           { "type" => "fileEmbedGroup", "attrs" => page2_folder1, "content" => [
                             { "type" => "fileEmbed", "attrs" => { "id" => product_file2.external_id, "uid" => SecureRandom.uuid } },
                           ] },
                           { "type" => "fileEmbedGroup", "attrs" => page2_folder2, "content" => [
                             { "type" => "fileEmbed", "attrs" => { "id" => product_file3.external_id, "uid" => SecureRandom.uuid } },
                           ] },
                         ])
          page3 = create(:rich_content, entity: product, title: "Page 3", description: [
                           { "type" => "fileEmbedGroup", "attrs" => page3_folder1, "content" => [
                             { "type" => "fileEmbed", "attrs" => { "id" => product_file4.external_id, "uid" => SecureRandom.uuid } },
                             { "type" => "fileEmbed", "attrs" => { "id" => product_file5.external_id, "uid" => SecureRandom.uuid } },
                           ] },
                         ])
          product_files_archive = product.product_files_archives.create
          product_files_archive.product_files = product.product_files
          product_files_archive.mark_in_progress!
          product_files_archive.mark_ready!

          expect(product.map_rich_content_files_and_folders).to eq(
            product_file1.id => { page_id: page1.external_id,
                                  page_title: page1.title.presence,
                                  folder_id: nil,
                                  folder_name: nil,
                                  file_id: product_file1.external_id,
                                  file_name: product_file1.name_displayable },
            product_file2.id => { page_id: page2.external_id,
                                  page_title: page2.title.presence,
                                  folder_id: page2_folder1["uid"],
                                  folder_name: "Untitled 1",
                                  file_id: product_file2.external_id,
                                  file_name: product_file2.name_displayable },
            product_file3.id => { page_id: page2.external_id,
                                  page_title: page2.title.presence,
                                  folder_id: page2_folder2["uid"],
                                  folder_name: "Untitled 2",
                                  file_id: product_file3.external_id,
                                  file_name: product_file3.name_displayable },
            product_file4.id => { page_id: page3.external_id,
                                  page_title: page3.title.presence,
                                  folder_id: page3_folder1["uid"],
                                  folder_name: page3_folder1["name"],
                                  file_id: product_file4.external_id,
                                  file_name: product_file4.name_displayable },
            product_file5.id => { page_id: page3.external_id,
                                  page_title: page3.title.presence,
                                  folder_id: page3_folder1["uid"],
                                  folder_name: page3_folder1["name"],
                                  file_id: product_file5.external_id,
                                  file_name: product_file5.name_displayable  }
          )
        end
      end
    end
  end

  describe "#has_stream_only_files?" do
    let(:product) { create(:product) }

    it "returns false if product has no files" do
      expect(product.has_stream_only_files?).to eq(false)
    end

    it "returns false if product only has non-streamable files" do
      product.product_files << create(:readable_document)
      product.product_files << create(:non_streamable_video)

      expect(product.has_stream_only_files?).to eq(false)
    end

    it "returns false if product has streamable files that are not marked as stream-only" do
      product.product_files << create(:streamable_video)

      expect(product.has_stream_only_files?).to eq(false)
    end

    it "returns true if product has streamable files that are marked as stream-only" do
      product.product_files << create(:readable_document)
      product.product_files << create(:streamable_video)
      product.product_files << create(:streamable_video, stream_only: true)

      expect(product.has_stream_only_files?).to eq(true)
    end
  end

  describe "#stream_only?" do
    let(:product) { create(:product) }

    it "returns false if product has a file that is not stream-only" do
      product.product_files << create(:streamable_video, stream_only: true)
      product.product_files << create(:readable_document)

      expect(product.stream_only?).to eq(false)
    end

    it "returns true if product only has stream-only files" do
      product.product_files << create(:streamable_video, stream_only: true)
      product.product_files << create(:streamable_video, stream_only: true)

      expect(product.stream_only?).to eq(true)
    end
  end

  describe "#save_files!" do
    def stub_s3_etags(etags_by_key)
      requested_keys = []
      resource = double("s3 resource")
      bucket = double("s3 bucket")
      allow(Aws::S3::Resource).to receive(:new).and_return(resource)
      allow(resource).to receive(:bucket).with(S3_BUCKET).and_return(bucket)
      allow(bucket).to receive(:object) do |key|
        requested_keys << key
        double("s3 object", etag: etags_by_key.fetch(key))
      end
      requested_keys
    end

    def s3_key_for(url)
      ProductFile.new(url:).s3_key
    end

    context "when called on a Link record" do
      let(:product) { create(:product_with_pdf_files_with_size) }

      it "reuses the same row across repeated identical editor retry requests" do
        product = create(:product)
        url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/retry/original/guide.pdf"

        5.times do
          temporary_id = SecureRandom.uuid
          rich_content_params = [{ "type" => "fileEmbed", "attrs" => { "id" => temporary_id, "uid" => SecureRandom.uuid } }]
          file_id_mappings = product.save_files!([{ external_id: temporary_id, url:, size: 123 }], rich_content_params, delete_missing: false)
          product_file = product.product_files.alive.sole

          expect(file_id_mappings).to eq(temporary_id => product_file.external_id)
          expect(rich_content_params.first.dig("attrs", "id")).to eq(product_file.external_id)
        end

        expect(product.product_files.alive.count).to eq(1)
      end

      it "returns file id mappings so consecutive saves reuse the canonical file id without a reload" do
        product = create(:product)
        url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/consecutive/original/guide.pdf"
        temporary_id = SecureRandom.uuid
        first_mapping = product.save_files!([{ external_id: temporary_id, url:, size: 123 }], [{ "type" => "fileEmbed", "attrs" => { "id" => temporary_id } }], delete_missing: false)
        canonical_id = first_mapping.fetch(temporary_id)

        expect do
          product.save_files!([{ external_id: canonical_id, url:, size: 123 }], [{ "type" => "fileEmbed", "attrs" => { "id" => canonical_id } }], delete_missing: false)
        end.not_to change { product.product_files.alive.count }
      end

      it "stores the Unicode normalization form of the key that is in storage" do
        # "música.pdf" with the "ú" precomposed (NFC) in the editor's payload vs decomposed (NFD,
        # what macOS uploads produce) in storage
        product = create(:product)
        submitted_key = "attachments/#{product.user.external_id}/unicode/original/m\u00FAsica.pdf"
        stored_key = submitted_key.unicode_normalize(:nfd)

        # Real S3 compares keys byte-for-byte, but the local test S3 normalizes Unicode keys and
        # would find the object under either form — stub the boundary to reproduce production.
        bucket = double(:bucket)
        allow(Aws::S3::Resource).to receive(:new).and_return(double(:resource, bucket:))
        allow(bucket).to receive(:object).with(submitted_key).and_return(double(:s3_object, exists?: false))
        allow(S3KeyUnicodeNormalization).to receive(:existing_variant).with(submitted_key).and_return(stored_key)

        product.save_files!(
          [{ external_id: SecureRandom.uuid, url: "#{S3_BASE_URL}#{submitted_key}", size: 123, display_name: "Música" }],
          delete_missing: false
        )

        expect(product.product_files.alive.sole.s3_key).to eq(stored_key)
      end

      it "stores the submitted URL as sent when its key is the one in storage" do
        product = create(:product)
        submitted_key = "attachments/#{product.user.external_id}/unicode/original/gu\u00EDa.pdf"

        bucket = double(:bucket)
        allow(Aws::S3::Resource).to receive(:new).and_return(double(:resource, bucket:))
        allow(bucket).to receive(:object).with(submitted_key).and_return(double(:s3_object, exists?: true))
        expect(S3KeyUnicodeNormalization).not_to receive(:existing_variant)

        product.save_files!(
          [{ external_id: SecureRandom.uuid, url: "#{S3_BASE_URL}#{submitted_key}", size: 123, display_name: "Guía" }],
          delete_missing: false
        )

        expect(product.product_files.alive.sole.s3_key).to eq(submitted_key)
      end

      it "dedupes files with different urls when their S3 ETag and size match" do
        product = create(:product)
        original_url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/fingerprint/original/guide.pdf"
        retried_url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/fingerprint-retry/original/guide.pdf"
        original_file = create(:product_file, link: product, url: original_url, size: 123)
        temporary_id = SecureRandom.uuid
        requested_keys = stub_s3_etags(
          s3_key_for(original_url) => "\"same-etag\"",
          s3_key_for(retried_url) => "\"same-etag\"",
        )

        expect do
          file_id_mappings = product.save_files!([{ external_id: temporary_id, url: retried_url, size: 123, display_name: "Guide" }], delete_missing: false)
          expect(file_id_mappings).to eq(temporary_id => original_file.external_id)
        end.not_to change { product.product_files.alive.count }
        expect(requested_keys).to include(s3_key_for(original_url), s3_key_for(retried_url))
      end

      it "keeps same-name same-size files with different S3 fingerprints separate" do
        product = create(:product)
        original_url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/fingerprint-a/original/guide.pdf"
        new_url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/fingerprint-b/original/guide.pdf"
        create(:product_file, link: product, url: original_url, size: 123, display_name: "Guide")
        requested_keys = stub_s3_etags(
          s3_key_for(original_url) => "\"first-etag\"",
          s3_key_for(new_url) => "\"second-etag\"",
        )

        expect do
          product.save_files!([{ external_id: SecureRandom.uuid, url: new_url, size: 123, display_name: "Guide" }], delete_missing: false)
        end.to change { product.product_files.alive.count }.by(1)
        expect(requested_keys).to include(s3_key_for(original_url), s3_key_for(new_url))
      end

      it "caps S3 fingerprint lookups when many same-size files share no matching ETag" do
        product = create(:product)
        cap = WithProductFiles::FINGERPRINT_MATCH_MAX_CANDIDATES
        new_url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/fingerprint-capped/original/guide.pdf"
        candidate_urls = (1..cap + 2).map { "#{S3_BASE_URL}attachments/#{product.user.external_id}/fingerprint-candidate-#{_1}/original/guide.pdf" }
        candidate_urls.each { create(:product_file, link: product, url: _1, size: 123) }
        requested_keys = stub_s3_etags(
          candidate_urls.each_with_index.to_h { |url, i| [s3_key_for(url), "\"candidate-etag-#{i}\""] }
            .merge(s3_key_for(new_url) => "\"submitted-etag\""),
        )

        expect do
          product.save_files!([{ external_id: SecureRandom.uuid, url: new_url, size: 123, display_name: "Guide" }], delete_missing: false)
        end.to change { product.product_files.alive.count }.by(1)
        expect(requested_keys.size).to eq(cap + 1)
      end

      it "prefers a referenced duplicate file row before the oldest matching row" do
        product = create(:product)
        url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/referenced/original/guide.pdf"
        create(:product_file, link: product, url:, size: 123, created_at: 2.days.ago)
        referenced_file = create(:product_file, link: product, url:, size: 123, created_at: 1.day.ago)
        create(:rich_content, entity: product, description: [
                 { "type" => "fileEmbed", "attrs" => { "id" => referenced_file.external_id, "uid" => SecureRandom.uuid } },
               ])
        temporary_id = SecureRandom.uuid

        expect do
          file_id_mappings = product.save_files!([{ external_id: temporary_id, url:, size: 123 }], delete_missing: false)
          expect(file_id_mappings).to eq(temporary_id => referenced_file.external_id)
        end.not_to change { product.product_files.alive.count }
      end

      it "prefers the oldest duplicate file row when none are referenced" do
        product = create(:product)
        url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/oldest/original/guide.pdf"
        oldest_file = create(:product_file, link: product, url:, size: 123, created_at: 2.days.ago)
        create(:product_file, link: product, url:, size: 123, created_at: 1.day.ago)
        temporary_id = SecureRandom.uuid

        expect do
          file_id_mappings = product.save_files!([{ external_id: temporary_id, url:, size: 123 }], delete_missing: false)
          expect(file_id_mappings).to eq(temporary_id => oldest_file.external_id)
        end.not_to change { product.product_files.alive.count }
      end

      it "enqueues a `PdfUnstampableNotifierJob` job when new stampable files are added" do
        product_files_params = product.product_files.each_with_object([]) { |file, params| params << { external_id: file.external_id, url: file.url } }
        product_files_params << { external_id: SecureRandom.uuid, pdf_stamp_enabled: false, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/23b2d41ac63a40b5afa1a99bf38a0982/original/nyt.pdf" }
        product_files_params << { external_id: SecureRandom.uuid, pdf_stamp_enabled: true, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/manual.pdf" }

        expect do
          product.save_files!(product_files_params)
        end.to change { product.product_files.alive.count }.by(2)

        expect(PdfUnstampableNotifierJob).to have_enqueued_sidekiq_job(product.id, false)
      end

      it "does not enqueue a `PdfUnstampableNotifierJob` job when new non-stampable files are added" do
        product_files_params = product.product_files.each_with_object([]) { |file, params| params << { external_id: file.external_id, url: file.url } }
        product_files_params << { external_id: SecureRandom.uuid, pdf_stamp_enabled: false, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/manual.pdf" }

        expect do
          product.save_files!(product_files_params)
        end.to change { product.product_files.alive.count }.by(1)

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "enqueues a `PdfUnstampableNotifierJob` job when existing files are marked as stampable" do
        expect(product.product_files.pdf.any?).to eq(true)

        product_files_params = product.product_files.each_with_object([]) { |file, params| params << { external_id: file.external_id, url: file.url, pdf_stamp_enabled: file.pdf? } }
        expect do
          product.save_files!(product_files_params)
        end.not_to change { product.product_files.alive.count }

        expect(PdfUnstampableNotifierJob).to have_enqueued_sidekiq_job(product.id, true)
      end

      it "does not enqueue a `PdfUnstampableNotifierJob` job when existing files are marked as non-stampable" do
        expect(product.product_files.pdf.present?).to eq(true)

        product.product_files.pdf.each { |file| file.update!(pdf_stamp_enabled: true) }

        product_files_params = product.product_files.each_with_object([]) { |file, params| params << { external_id: file.external_id, url: file.url, pdf_stamp_enabled: false } }
        expect do
          product.save_files!(product_files_params)
        end.not_to change { product.product_files.alive.count }

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "does not enqueue a `PdfUnstampableNotifierJob` job when existing files are removed" do
        expect do
          product.save_files!([])
        end.to change { product.product_files.alive.count }.by(-3)

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "does not enqueue a `PdfUnstampableNotifierJob` job when no changes are made to files" do
        product_files_params = product.product_files.each_with_object([]) { |file, acc| acc << { external_id: file.external_id, url: file.url } }

        expect do
          product.save_files!(product_files_params)
        end.not_to change { product.product_files.alive.count }

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "does not enqueue a `PdfUnstampableNotifierJob` job for a non-product resource" do
        post = create(:installment)

        expect do
          post.save_files!([{ external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{post.user.external_id}/manual.pdf" }])
        end.to change { post.product_files.alive.count }.by(1)

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "sets content_updated_at when new files are added" do
        product_files_params = product.product_files.each_with_object([]) { |file, acc| acc << { external_id: file.external_id, url: file.url } }
        product_files_params << { external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/pic.jpg" }
        product_files_params << { external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/2/original/chapter2.mp4" }

        freeze_time do
          expect do
            product.save_files!(product_files_params)
          end.to change { product.product_files.alive.count }.by(2)

          expect(product.content_updated_at_changed?).to eq true
          expect(product.content_updated_at).to eq Time.current
        end
      end

      it "does not set content_updated_at when existing files are removed" do
        expect do
          product.save_files!([{ external_id: product.product_files.first.external_id, url: product.product_files.first.url }])
        end.to change { product.product_files.alive.count }.by(-2)

        expect(product.content_updated_at_changed?).to eq false
      end

      describe "storage URL ownership" do
        let(:product) { create(:product) }
        let(:other_seller) { create(:user) }

        def save_url(url, **attrs)
          product.save_files!([{ external_id: SecureRandom.uuid, url:, **attrs }], delete_missing: false)
        end

        it "accepts a file uploaded to the owner's own folder" do
          expect { save_url("#{S3_BASE_URL}attachments/#{product.user.external_id}/abc/original/own.pdf") }
            .to change { product.product_files.alive.count }.by(1)
        end

        it "rejects a file under another seller's folder" do
          url = "#{S3_BASE_URL}attachments/#{other_seller.external_id}/abc/original/theirs.pdf"

          expect { save_url(url) }.to raise_error(ActiveRecord::RecordInvalid, /Please provide a valid file URL/)
          expect(product.product_files.where(url:)).to be_empty
          expect(product.errors.full_messages).to include("Please provide a valid file URL.")
        end

        it "accepts an upload of a collaborator on the product, not of a collaborator on another product" do
          collaborator = create(:user)
          create(:collaborator, affiliate_user: collaborator, seller: product.user, products: [product])
          outsider = create(:user)
          create(:collaborator, affiliate_user: outsider, seller: product.user, products: [create(:product, user: product.user)])

          expect { save_url("#{S3_BASE_URL}attachments/#{collaborator.external_id}/abc/original/theirs.pdf") }
            .to change { product.product_files.alive.count }.by(1)
          expect { save_url("#{S3_BASE_URL}attachments/#{outsider.external_id}/abc/original/theirs.pdf") }
            .to raise_error(ActiveRecord::RecordInvalid)
        end

        it "rejects a key outside the attachments folders" do
          expect { save_url("#{S3_BASE_URL}exports/z.csv") }.to raise_error(ActiveRecord::RecordInvalid)
          expect { save_url("#{S3_BASE_URL}.env") }.to raise_error(ActiveRecord::RecordInvalid)
        end

        it "rejects a path that climbs out of the owner's folder" do
          own = "#{S3_BASE_URL}attachments/#{product.user.external_id}"

          expect { save_url("#{own}/../#{other_seller.external_id}/abc/original/theirs.pdf") }.to raise_error(ActiveRecord::RecordInvalid)
          expect { save_url("#{own}/..%2F#{other_seller.external_id}/theirs.pdf") }.to raise_error(ActiveRecord::RecordInvalid)
        end

        it "rejects pointing an existing file at another seller's key" do
          file = create(:product_file, link: product, url: "#{S3_BASE_URL}attachments/#{product.user.external_id}/abc/original/own.pdf")
          url = "#{S3_BASE_URL}attachments/#{other_seller.external_id}/abc/original/theirs.pdf"

          expect { product.save_files!([{ external_id: file.external_id, url: }], delete_missing: false) }.to raise_error(ActiveRecord::RecordInvalid)
          expect(file.reload.url).not_to eq(url)
        end

        it "keeps an existing file whose URL predates the check" do
          file = create(:product_file, link: product, url: "#{S3_BASE_URL}attachments/legacyguid/original/old.pdf")

          expect { product.save_files!([{ external_id: file.external_id, url: file.url, display_name: "Renamed" }], delete_missing: false) }.not_to raise_error
          expect(file.reload.display_name).to eq("Renamed")
        end

        context "when a renamed file is saved again with the URL it had before the rename" do
          let(:stale_url) { "#{S3_BASE_URL}attachments/legacyguid/original/old.pdf" }
          let(:file) { create(:product_file, link: product, url: stale_url) }

          before do
            allow(MultipartTransfer).to receive(:transfer_to_s3).and_return("attachments/renamedguid/original/New name.pdf")
            file.update!(display_name: "New name")
            file.rename_in_storage
          end

          it "keeps the stored URL and saves the other changes" do
            renamed_url = file.reload.url
            expect(renamed_url).to eq("#{S3_BASE_URL}attachments/renamedguid/original/New name.pdf")

            expect { product.save_files!([{ external_id: file.external_id, url: stale_url, description: "Updated" }], delete_missing: false) }
              .not_to change { product.product_files.alive.count }
            expect(file.reload.url).to eq(renamed_url)
            expect(file.description).to eq("Updated")
            expect(product.errors).to be_empty
          end

          it "still rejects the old URL for a new file" do
            file

            expect { save_url(stale_url) }.to raise_error(ActiveRecord::RecordInvalid, /Please provide a valid file URL/)
          end
        end

        it "rejects a key outside the attachments folders for an existing file" do
          file = create(:product_file, link: product, url: "#{S3_BASE_URL}attachments/#{product.user.external_id}/abc/original/own.pdf")

          expect { product.save_files!([{ external_id: file.external_id, url: "#{S3_BASE_URL}exports/z.csv" }], delete_missing: false) }.to raise_error(ActiveRecord::RecordInvalid)
          expect(file.reload.url).to end_with("/own.pdf")
        end

        it "accepts a file the owner already has on another product or post" do
          url = "#{S3_BASE_URL}attachments/legacyguid/original/old.pdf"
          create(:product_file, link: create(:product, user: product.user), url:)
          post_url = "#{S3_BASE_URL}attachments/postguid/original/post.pdf"
          create(:product_file, link: nil, installment: create(:installment, seller: product.user, link: nil), url: post_url)

          expect { save_url(url) }.to change { product.product_files.alive.count }.by(1)
          expect { save_url(post_url) }.to change { product.product_files.alive.count }.by(1)
        end

        it "rejects a file another seller has on their product" do
          url = "#{S3_BASE_URL}attachments/legacyguid/original/old.pdf"
          create(:product_file, link: create(:product, user: other_seller), url:)

          expect { save_url(url) }.to raise_error(ActiveRecord::RecordInvalid)
        end

        it "accepts a Dropbox import of the owner" do
          url = "#{S3_BASE_URL}attachments/dropboxguid/original/import.pdf"
          create(:dropbox_file, user: product.user, s3_url: url, state: "successfully_uploaded")

          expect { save_url(url) }.to change { product.product_files.alive.count }.by(1)
        end

        it "accepts an external link" do
          expect { save_url("https://example.com/guide", filetype: "link", display_name: "Guide") }.to change { product.product_files.alive.count }.by(1)
        end
      end

      describe "subtitle storage URL ownership" do
        let(:product) { create(:product) }
        let(:other_seller) { create(:user) }
        let(:video) { create(:streamable_video, link: product, url: "#{S3_BASE_URL}attachments/#{product.user.external_id}/abc/original/video.mp4") }

        def save_subtitles(*urls, file: video)
          subtitle_files = urls.map { { url: _1, language: "English" } }
          product.save_files!([{ external_id: file.external_id, url: file.url, subtitle_files: }], delete_missing: false)
        end

        it "accepts a subtitle uploaded to the owner's own folder" do
          url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/abc/original/own.srt"

          expect { save_subtitles(url) }.to change { video.subtitle_files.alive.count }.by(1)
          expect(video.subtitle_files.alive.sole.url).to eq(url)
        end

        it "rejects a subtitle under another seller's folder" do
          url = "#{S3_BASE_URL}attachments/#{other_seller.external_id}/abc/original/theirs.srt"

          expect { save_subtitles(url) }.to raise_error(ActiveRecord::RecordInvalid, /Please provide a valid file URL/)
          expect(SubtitleFile.where(url:)).to be_empty
          expect(product.errors.full_messages).to eq(["Please provide a valid file URL."])
        end

        it "rejects a subtitle key outside the attachments folders or one that climbs out of the owner's folder" do
          own = "#{S3_BASE_URL}attachments/#{product.user.external_id}"

          expect { save_subtitles("#{S3_BASE_URL}exports/z.srt") }.to raise_error(ActiveRecord::RecordInvalid)
          expect { save_subtitles("#{own}/../#{other_seller.external_id}/abc/original/theirs.srt") }.to raise_error(ActiveRecord::RecordInvalid)
          expect(video.subtitle_files.count).to eq(0)
        end

        it "rejects a subtitle another seller has on their file" do
          url = "#{S3_BASE_URL}attachments/legacyguid/original/theirs.vtt"
          create(:subtitle_file, product_file: create(:streamable_video, link: create(:product, user: other_seller)), url:)

          expect { save_subtitles(url) }.to raise_error(ActiveRecord::RecordInvalid)
        end

        it "keeps a subtitle the file already has, whatever its key" do
          legacy = create(:subtitle_file, product_file: video, url: "#{S3_BASE_URL}attachments/legacyguid/original/old.srt")
          foreign = create(:subtitle_file, product_file: video, url: "#{S3_BASE_URL}attachments/#{other_seller.external_id}/abc/original/kept.srt")

          expect do
            product.save_files!([{ external_id: video.external_id, url: video.url, subtitle_files: [{ url: legacy.url, language: "Deutsch" }, { url: foreign.url, language: "English" }] }], delete_missing: false)
          end.not_to raise_error
          expect(legacy.reload).to have_attributes(language: "Deutsch", deleted_at: nil)
          expect(foreign.reload.deleted_at).to be_nil
        end

        it "accepts a subtitle the owner already has on another file" do
          url = "#{S3_BASE_URL}attachments/legacyguid/original/old.srt"
          create(:subtitle_file, product_file: create(:streamable_video, link: create(:product, user: product.user)), url:)

          expect { save_subtitles(url) }.to change { video.subtitle_files.alive.count }.by(1)
        end

        it "rejects another seller's subtitle on a post's file" do
          post = create(:installment, seller: product.user, link: nil)
          url = "#{S3_BASE_URL}attachments/#{other_seller.external_id}/abc/original/theirs.srt"
          file_url = "#{S3_BASE_URL}attachments/#{product.user.external_id}/abc/original/post.mp4"

          expect { post.save_files!([{ external_id: SecureRandom.uuid, url: file_url, subtitle_files: [{ url:, language: "English" }] }]) }
            .to raise_error(ActiveRecord::RecordInvalid, /Please provide a valid file URL/)
          expect(SubtitleFile.where(url:)).to be_empty
        end
      end

      it "updates file attributes" do
        product_files_params = product.product_files.each_with_object([]) { |file, acc| acc << { external_id: file.external_id, url: file.url } }

        product_files_params[0].merge!({ position: 2, display_name: "new book name", description: "new_description" })
        product_files_params << { external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/pic.jpg", size: 2, position: 0 }
        product_files_params << { external_id: SecureRandom.uuid, url: "http://www.gum.road", size: "", filetype: "link", position: 1, display_name: "link file" }

        expect do
          product.save_files!(product_files_params)
        end.to change { product.product_files.alive.count }.by(2)

        book_file = product.product_files[0].reload
        expect(book_file.display_name).to eq("new book name")
        expect(book_file.description).to eq("new_description")
        expect(book_file.position).to eq(2)

        pic_file = product.product_files[3].reload
        expect(pic_file.position).to eq(0)

        link_file = product.product_files[4].reload
        expect(link_file.filetype).to eq("link")
        expect(link_file.display_name).to eq("link file")
        expect(link_file.position).to eq(1)
      end

      it "raises error on the product if url is invalid when creating an external link file" do
        product_files_params = product.product_files.each_with_object([]) { |file, acc| acc << { external_id: file.external_id, url: file.url } }
        product_files_params << { external_id: SecureRandom.uuid, url: "gum.road", size: "", filetype: "link" }

        expect do
          product.save_files!(product_files_params)
        end.to change { product.product_files.alive.count }.by(0)
           .and raise_error(ActiveRecord::RecordInvalid)

        expect(product.errors.full_messages).to include("gum.road is not a valid URL.")
      end

      it "preserves folder_id on file if folder is deleted" do
        product = create(:product)
        folder_1 = create(:product_folder, link: product, name: "Test Folder 1")
        folder_2 = create(:product_folder, link: product, name: "Test Folder 2")

        file_1 = create(:product_file, link: product, description: "pencil", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/pencil.png", folder_id: folder_1.id)
        file_2 = create(:product_file, link: product, description: "manual", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{product.user.external_id}/manual.pdf", folder_id: folder_2.id)

        product_files_params = product.product_files.each_with_object([]) { |file, acc| acc << { external_id: file.external_id, url: file.url, folder_id: file.folder_id } }

        folder_2.mark_deleted!

        product_files_params[1].merge!({ folder_id: nil })
        product.save_files!(product_files_params)

        expect(product.product_folders.reload.count).to eq(1)
        expect(folder_2.reload.deleted?).to eq(true)
        expect(file_1.reload.folder_id).to eq(folder_1.id)
        expect(file_2.reload.folder_id).to eq(folder_2.id)
      end

      it "preserves folder_id on file if folder does not exist" do
        product = create(:product)
        file = create(:readable_document, link: product, folder_id: 1000)
        product.save_files!([{ external_id: file.external_id, url: file.url, folder_id: nil }])
        expect(file.reload.folder_id).to eq(1000)
      end

      it "sets folder_id to nil if file is moved out of folder" do
        product = create(:product)
        folder = create(:product_folder, link: product)
        file_1 = create(:readable_document, folder:, link: product)
        file_2 = create(:streamable_video, folder:, link: product)
        file_3 = create(:listenable_audio, link: product)

        product_files_params = product.product_files.each_with_object([]) { |file, acc| acc << { external_id: file.external_id, url: file.url, folder_id: file.folder_id } }

        product_files_params[1].merge!({ folder_id: nil })
        product.save_files!(product_files_params)

        expect(file_1.reload.folder_id).to eq(folder.id)
        expect(file_2.reload.folder_id).to eq(nil)
        expect(file_3.reload.folder_id).to eq(nil)
      end

      it "respects the `modified` flag if present on file" do
        product = create(:product)
        file_1 = create(:readable_document, display_name: "name 1", link: product)
        file_2 = create(:streamable_video, display_name: "name 2", link: product)
        file_3 = create(:listenable_audio, display_name: "name 3", link: product)

        product_files_params = [
          {
            external_id: file_1.external_id,
            display_name: "new name 1",
            url: file_1.url,
            modified: "false"
          },
          {
            external_id: file_2.external_id,
            display_name: "new name 2",
            url: file_2.url,
            modified: "true"
          },
          {
            # Files without a `modified` flag are treated as `modified: true`
            external_id: file_3.external_id,
            display_name: "new name 3",
            url: file_2.url,
          }
        ]

        product.save_files!(product_files_params)

        expect(file_1.reload.display_name).to eq "name 1"
        expect(file_2.reload.display_name).to eq "new name 2"
        expect(file_3.reload.display_name).to eq "new name 3"
      end
    end

    context "when called on an Installment record" do
      let(:installment) { create(:installment) }

      it "does not enqueue a `PdfUnstampableNotifierJob` job when a new file is added" do
        expect do
          installment.save_files!([{ external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{installment.user.external_id}/pic.jpg" }])
        end.to change { installment.product_files.alive.count }.by(1)

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "does not enqueue a `PdfUnstampableNotifierJob` job when a file is removed" do
        installment.save_files!([{ external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{installment.user.external_id}/pic.jpg" }])

        expect do
          installment.save_files!([])
        end.to change { installment.product_files.alive.count }.by(-1)

        expect(PdfUnstampableNotifierJob.jobs.size).to eq(0)
      end

      it "generates the product files archive" do
        expect do
          installment.save_files!([{ external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{installment.user.external_id}/pic.jpg" }])
        end.to change { installment.product_files.alive.count }.by(1)

        expect(installment.product_files_archives.size).to eq(1)
        expect(installment.product_files_archives.alive.size).to eq(1)
        expect(installment.product_files_archives.alive.first.url.split("/").last).to include(installment.name.split(" ").first)
      end
    end
  end

  describe "#folder_to_files_mapping" do
    it "returns an empty hash when there aren't folders with files" do
      file1 = create(:product_file, display_name: "First file")
      product = create(:product)
      product.product_files = [file1]

      create(:rich_content, entity: product, title: "Page 1", description: [
               { "type" => "fileEmbed", "attrs" => { "id" => file1.external_id, "uid" => SecureRandom.uuid } },
             ])
      create(:rich_content, entity: product, title: "Page 2", description: [
               { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Ignore me" }] },
             ])

      expect(product.folder_to_files_mapping).to eq({})
    end

    it "returns the proper mapping when there are folders with files" do
      file1 = create(:product_file, display_name: "First file")
      file2 = create(:product_file, display_name: "Second file")
      file3 = create(:product_file, display_name: "Third file")
      file4 = create(:product_file, display_name: "Fourth file")
      product = create(:product)
      product.product_files = [file1, file2, file3, file4]
      product.save!
      page2_folder1 = { "name" => "", "uid" => SecureRandom.uuid }
      page2_folder2 = { "name" => "", "uid" => SecureRandom.uuid }
      create(:rich_content, entity: product, title: "Page 1", description: [
               { "type" => "fileEmbed", "attrs" => { "id" => file1.external_id, "uid" => SecureRandom.uuid } },
             ])
      create(:rich_content, entity: product, title: "Page 2", description: [
               { "type" => "fileEmbedGroup", "attrs" => page2_folder1, "content" => [
                 { "type" => "fileEmbed", "attrs" => { "id" => file2.external_id, "uid" => SecureRandom.uuid } },
               ] },
               { "type" => "fileEmbedGroup", "attrs" => page2_folder2, "content" => [
                 { "type" => "fileEmbed", "attrs" => { "id" => file3.external_id, "uid" => SecureRandom.uuid } },
                 { "type" => "fileEmbed", "attrs" => { "id" => file4.external_id, "uid" => SecureRandom.uuid } },
               ] },
             ])

      expect(product.folder_to_files_mapping).to eq(
        page2_folder1["uid"] => [file2.id],
        page2_folder2["uid"] => [file3.id, file4.id],
      )
    end
  end

  describe "#generate_folder_archive!" do
    let(:product) { create(:product) }
    let(:folder_id) { SecureRandom.uuid }

    def folder_group(files, uid:)
      { "type" => "fileEmbedGroup", "attrs" => { "name" => "", "uid" => uid },
        "content" => files.map { |file| { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } } } }
    end

    it "creates an archive for the requested folder only" do
      files = create_list(:product_file, 2, link: product)
      other_files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id), folder_group(other_files, uid: SecureRandom.uuid)])

      expect { product.generate_folder_archive!(folder_id) }.to change { product.product_files_archives.folder_archives.alive.count }.from(0).to(1)
      archive = product.product_files_archives.folder_archives.alive.last
      expect(archive.folder_id).to eq(folder_id)
      expect(archive.product_files).to match_array(files)
    end

    it "skips a folder with a single archivable file and a folder that is not in the content" do
      file = create(:product_file, link: product)
      create(:rich_content, entity: product, description: [folder_group([file], uid: folder_id)])

      expect { product.generate_folder_archive!(folder_id) }.not_to change { product.product_files_archives.count }
      expect { product.generate_folder_archive!(SecureRandom.uuid) }.not_to change { product.product_files_archives.count }
    end

    it "does nothing while an alive archive exists for the folder, including one that just failed" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
      product.product_files_archives.create!(folder_id:, product_files: files).mark_failed!

      expect { product.generate_folder_archive!(folder_id) }.not_to change { product.product_files_archives.count }
    end

    it "replaces a failed archive once its cooldown has passed" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
      # travel_to drops the fraction of a second, so the failure is stamped on a whole one.
      failed = travel_to(Time.current) { product.product_files_archives.create!(folder_id:, product_files: files).tap(&:mark_failed!) }

      travel_to(ProductFilesArchive::FAILED_REBUILD_COOLDOWN.from_now) do
        product.generate_folder_archive!(folder_id)

        expect(failed.reload).to be_deleted
        archive = product.product_files_archives.folder_archives.alive.find_by!(folder_id:)
        expect(archive).to be_queueing
        expect(archive.product_files).to match_array(files)
        expect { product.generate_folder_archive!(folder_id) }.not_to change { product.product_files_archives.count }
      end
    end

    it "never replaces an archive that is too large" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
      product.product_files_archives.create!(folder_id:, product_files: files).mark_too_large!

      travel_to(1.month.from_now) do
        expect { product.generate_folder_archive!(folder_id) }.not_to change { product.product_files_archives.count }
      end
    end
  end

  describe "#invalidate_stale_folder_archives!" do
    it "deletes archives holding the provided files and does not build replacements" do
      product = create(:product)
      file1 = create(:product_file, link: product)
      file2 = create(:product_file, link: product)
      folder_id = SecureRandom.uuid
      description = [
        { "type" => "fileEmbedGroup", "attrs" => { "name" => "folder 1", "uid" => folder_id }, "content" => [
          { "type" => "fileEmbed", "attrs" => { "id" => file1.external_id, "uid" => SecureRandom.uuid } },
          { "type" => "fileEmbed", "attrs" => { "id" => file2.external_id, "uid" => SecureRandom.uuid } },
        ] }]
      create(:rich_content, entity: product, description:)

      archive = product.product_files_archives.create!(folder_id:, product_files: product.product_files)
      archive.mark_in_progress!
      archive.mark_ready!

      expect { product.invalidate_stale_folder_archives! }.to_not change { archive.reload.deleted? }
      expect { product.invalidate_stale_folder_archives!(for_files: [file1]) }.to change { archive.reload.deleted? }.from(false).to(true)
      expect(product.product_files_archives.folder_archives.alive).to be_empty
    end

    it "deletes a ready archive that holds a file since switched to stream-only" do
      product = create(:product)
      files = create_list(:product_file, 3, link: product)
      folder_id = SecureRandom.uuid
      create(:rich_content, entity: product, description: [
               { "type" => "fileEmbedGroup", "attrs" => { "name" => "folder 1", "uid" => folder_id }, "content" => files.map do |file|
                 { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }
               end }])
      archive = product.product_files_archives.create!(folder_id:, product_files: files)
      archive.mark_in_progress!
      archive.mark_ready!

      files.last.update!(stream_only: true)

      expect { Link.find(product.id).invalidate_stale_folder_archives! }.to change { archive.reload.deleted? }.from(false).to(true)
    end
  end

  describe "#generate_entity_archive!" do
    it "generates an entity archive" do
      installment = create(:installment)
      file1 = create(:product_file, display_name: "First file", link: nil, installment:)
      file2 = create(:product_file, display_name: "Second file", link: nil, installment:)

      expect { installment.generate_entity_archive! }.to change { installment.product_files_archives.entity_archives.alive.count }.from(0).to(1)
      expect(installment.product_files_archives.entity_archives.alive.last.product_files).to eq([file1, file2])
    end

    it "deletes the previous archive" do
      installment = create(:installment)
      file1 = create(:product_file, display_name: "First file", link: nil, installment:)
      file2 = create(:product_file, display_name: "Second file", link: nil, installment:)

      archive = installment.product_files_archives.create!(product_files: installment.product_files)
      archive.mark_in_progress!
      archive.mark_ready!

      expect { installment.generate_entity_archive! }.to_not change { installment.product_files_archives.entity_archives.alive.count }
      expect(archive.reload.alive?).to eq(false)
      expect(installment.product_files_archives.entity_archives.alive.last.product_files).to eq([file1, file2])
    end
  end

  describe "#has_files?" do
    it "returns false if product has no files" do
      product = create(:product)
      expect(product.has_files?).to eq(false)
    end

    it "returns true if product has alive files" do
      product = create(:product_with_pdf_files_with_size)
      expect(product.has_files?).to eq(true)

      product.product_files.each(&:mark_deleted!)
      expect(product.has_files?).to eq(false)
    end
  end

  describe "#has_been_transcoded?" do
    before do
      @product = create(:product)
      file_1 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4")
      @product.product_files << file_1

      @transcoded_video = create(:transcoded_video, streamable: file_1, is_hls: true)
      @transcoded_video_2 = create(:transcoded_video, streamable: file_1, is_hls: true)
    end

    it "indicates that it has been transcoded if one of the transcoded videos are completed" do
      expect(@product.has_been_transcoded?).to be(true)

      @transcoded_video_2.update_column(:state, "processing")

      expect(@product.has_been_transcoded?).to be(true)
    end

    it "indicates that it hasn't been transcoded if none of the transcoded videos are completed" do
      @transcoded_video.update_column(:state, "processing")
      @transcoded_video_2.update_column(:state, "processing")

      expect(@product.has_been_transcoded?).to be(false)

      @transcoded_video.update_column(:state, "error")
      @transcoded_video_2.update_column(:state, "error")

      expect(@product.has_been_transcoded?).to be(false)

      not_yet_analyzed_product = create(:product)
      file = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4")
      not_yet_analyzed_product.product_files << file
      expect(not_yet_analyzed_product.has_been_transcoded?).to be(false)
    end
  end

  describe "#transcode_videos!" do
    it "adds delay if there are too many videos", :freeze_time do
      product = create(:product)
      files = create_list(:streamable_video, 7, link: product, analyze_completed: true)
      product.transcode_videos!(first_batch_size: 5)

      files.first(5).each do |file|
        expect(TranscodeVideoForStreamingWorker).to have_enqueued_sidekiq_job(file.id, "ProductFile").immediately
      end
      expect(TranscodeVideoForStreamingWorker).to have_enqueued_sidekiq_job(files[5].id, "ProductFile").at((5 * 5).minutes.from_now)
      expect(TranscodeVideoForStreamingWorker).to have_enqueued_sidekiq_job(files[6].id, "ProductFile").at((6 * 5).minutes.from_now)
    end
  end
end
