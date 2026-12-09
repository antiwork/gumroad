# frozen_string_literal: true

require "spec_helper"

describe PdfStampingService::StampForPurchase do
  describe ".perform!" do
    let(:product) { create(:product) }
    let(:purchase) { create(:purchase, link: product) }

    before do
      purchase.create_url_redirect!
    end

    context "with stampable PDFs" do
      let!(:product_file_one) { create(:readable_document, pdf_stamp_enabled: true) }

      before do
        product.product_files << product_file_one
      end

      it "creates stamp_pdf and updates url_redirect" do
        url_redirect = purchase.url_redirect
        expect do
          expect(described_class.perform!(purchase)).to be(true)
        end.to change { url_redirect.reload.stamped_pdfs.count }.by(1)

        stamped_pdf = url_redirect.stamped_pdfs.first
        expect(stamped_pdf.product_file).to eq(product_file_one)
        expect(stamped_pdf.url).to match(/#{AWS_S3_ENDPOINT}/o)
        expect(url_redirect.reload.is_done_pdf_stamping?).to eq(true)
      end

      it "keeps a files-ready request recorded while stamping" do
        allow(described_class).to receive(:process_product_file) do
          PdfStampingService.request_buyer_notification!(purchase.id)
          OpenStruct.new(success?: true)
        end

        expect(described_class.perform!(purchase)).to be(true)

        url_redirect = purchase.url_redirect.reload
        expect(url_redirect.is_done_pdf_stamping?).to be(true)
        expect(url_redirect.files_ready_notification_requested?).to be(true)
      end

      context "with a mix of encrypted and password-protected PDFs" do
        let!(:openable_encrypted_file) { create(:readable_document, pdf_stamp_enabled: true, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/encrypted_pdf.pdf") }
        let!(:password_protected_file) { create(:readable_document, pdf_stamp_enabled: true, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/password_protected_pdf.pdf") }
        let!(:stamping_disabled_file) { create(:readable_document, pdf_stamp_enabled: false, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/encrypted_pdf.pdf") }

        before do
          product.product_files << product_file_one
          product.product_files << openable_encrypted_file
          product.product_files << password_protected_file
          product.product_files << stamping_disabled_file
        end

        it "stamps the readable and decryptable files and raises for the password-protected one" do
          url_redirect = purchase.url_redirect

          error_message = \
            "Failed to stamp 1 file(s) for purchase #{purchase.id} - " \
            "File #{password_protected_file.id}: PDF::Reader::EncryptedPDFError: Invalid password ()"
          expect do
            expect do
              expect(described_class.perform!(purchase)).to be(true)
            end.to change { url_redirect.reload.stamped_pdfs.count }.by(2)
          end.to raise_error(PdfStampingService::Error).with_message(error_message)

          stamped_file_ids = url_redirect.stamped_pdfs.pluck(:product_file_id)
          expect(stamped_file_ids).to match_array([product_file_one.id, openable_encrypted_file.id])
          url_redirect.stamped_pdfs.each { expect(_1.url).to match(/#{AWS_S3_ENDPOINT}/o) }
          expect(url_redirect.reload.is_done_pdf_stamping?).to eq(false)
        end
      end
    end

    # A file the stamping check flagged unstampable is never stamped and never gets a copy.
    # Counting it as a failure raised ActiveRecord::RecordInvalid, which no rescue covers: the job
    # burned its retries, is_done_pdf_stamping stayed clear and the buyer waited for good.
    context "when the only stamp-enabled file is already flagged unstampable" do
      let!(:unstampable_file) { create(:readable_document, pdf_stamp_enabled: true, stampable_pdf: false) }

      before { product.product_files << unstampable_file }

      it "finishes the purchase without stamping it" do
        url_redirect = purchase.url_redirect

        expect do
          expect(described_class.perform!(purchase)).to be(true)
        end.not_to change { url_redirect.reload.stamped_pdfs.count }

        expect(url_redirect.reload.is_done_pdf_stamping?).to be(true)
      end
    end

    # The check runs while a stamp is in flight, so the file can be flagged after it was selected.
    context "when the check flags a file after it was selected" do
      let!(:flag_later_file) { create(:readable_document, pdf_stamp_enabled: true) }

      before do
        product.product_files << flag_later_file
        allow_any_instance_of(ProductFile).to receive(:cannot_be_stamped?).and_return(true)
      end

      it "records no copy for it and still finishes" do
        url_redirect = purchase.url_redirect

        expect do
          expect(described_class.perform!(purchase)).to be(true)
        end.not_to change { url_redirect.reload.stamped_pdfs.count }

        expect(url_redirect.reload.is_done_pdf_stamping?).to be(true)
      end
    end

    context "when the product doesn't have stampable PDFs" do
      it "does nothing" do
        expect(described_class.perform!(purchase)).to eq(nil)
      end
    end
  end
end
