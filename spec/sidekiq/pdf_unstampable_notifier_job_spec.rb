# frozen_string_literal: true

require "spec_helper"

describe PdfUnstampableNotifierJob do
  describe "#perform" do
    let!(:product) { create(:product_with_pdf_file) }

    it "groups failures across products for one seller without suppressing another seller's email" do
      other = create(:product_with_pdf_file, user: product.user)
      separate = create(:product_with_pdf_file)
      products = [product, other, separate]
      products.each do |item|
        item.product_files.alive.pdf.each { _1.update!(pdf_stamp_enabled: true) }
      end
      allow(PdfStampingService).to receive(:can_stamp_file?).and_return(false)

      expect do
        products.each { described_class.new.perform(_1.id, false, true, "same-run") }
      end.to have_enqueued_mail(ContactingCreatorMailer, :account_pdf_stamping_failures).exactly(2).times
    end

    it "retains the run's summary claim beyond the delivery delay" do
      product.product_files.alive.pdf.each { _1.update!(pdf_stamp_enabled: true) }
      allow(PdfStampingService).to receive(:can_stamp_file?).and_return(false)

      described_class.new.perform(product.id, false, true, "large-run")

      expect($redis.ttl(RedisKey.pdf_stamping_summary(product.user_id, "large-run"))).to be > described_class::SUMMARY_DELAY.to_i
    end

    it "does not notify seller if a pdf is stampable" do
      product.product_files.alive.pdf.each { |product_file| product_file.update!(pdf_stamp_enabled: true) }

      expect(PdfStampingService).to receive(:can_stamp_file?).and_return(true)
      expect do
        described_class.new.perform(product.id)
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :unstampable_pdf_notification)
    end

    it "does nothing if no files have pdf stamping enabled" do
      expect(PdfStampingService).not_to receive(:can_stamp_file?)
      expect do
        described_class.new.perform(product.id)
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :unstampable_pdf_notification)
    end

    it "notifies seller if a pdf can't be stamped" do
      product.product_files.alive.pdf.each { |product_file| product_file.update!(pdf_stamp_enabled: true) }

      expect(PdfStampingService).to receive(:can_stamp_file?).and_return(false)
      expect do
        described_class.new.perform(product.id)
      end.to have_enqueued_mail(ContactingCreatorMailer, :unstampable_pdf_notification)
    end

    it "does not try to stamp a pdf that has already been marked as stampable or non-stampable" do
      product.product_files.alive.pdf.each { |product_file| product_file.update!(pdf_stamp_enabled: true, stampable_pdf: false) }
      create(:readable_document, link: product, pdf_stamp_enabled: true, stampable_pdf: true)

      expect(PdfStampingService).not_to receive(:can_stamp_file?)
      expect do
        described_class.new.perform(product.id)
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :unstampable_pdf_notification)
    end

    context "with eligible sale" do
      let(:purchase) { create(:purchase, link: product) }

      before do
        create(:merchant_account, user: nil)
        product.product_files.alive.pdf.each { |product_file| product_file.update!(pdf_stamp_enabled: true) }
        purchase.create_url_redirect!
        BackfillPdfStampsJob.jobs.clear
      end

      it "enqueues one backfill job for existing sales" do
        expect(PdfStampingService).to receive(:can_stamp_file?).and_return(true)
        expect do
          described_class.new.perform(product.id)
        end.not_to have_enqueued_mail(ContactingCreatorMailer, :unstampable_pdf_notification)
        expect(BackfillPdfStampsJob.jobs.size).to eq(1)
        expect(BackfillPdfStampsJob).to have_enqueued_sidekiq_job(product.id).on("low")
      end

      it "does not start a second chain when the save already enqueued one" do
        expect(PdfStampingService).to receive(:can_stamp_file?).and_return(true)

        described_class.new.perform(product.id, true)

        expect(BackfillPdfStampsJob.jobs).to be_empty
      end
    end

    it "starts one backfill for a bulk flip even when every PDF was already known stampable" do
      product.product_files.alive.pdf.each { _1.update!(pdf_stamp_enabled: true, stampable_pdf: true) }
      BackfillPdfStampsJob.jobs.clear

      described_class.new.perform(product.id, false, true)

      expect(BackfillPdfStampsJob.jobs.map { _1["args"] }).to eq([[product.id]])
    end

    it "still backfills known stampable PDFs when newly checked PDFs are unstampable" do
      product.product_files.alive.pdf.each { _1.update!(pdf_stamp_enabled: true) }
      create(:readable_document, link: product, pdf_stamp_enabled: true, stampable_pdf: true)
      BackfillPdfStampsJob.jobs.clear
      expect(PdfStampingService).to receive(:can_stamp_file?).and_return(false)

      described_class.new.perform(product.id, false, true)

      expect(BackfillPdfStampsJob.jobs.map { _1["args"] }).to eq([[product.id]])
    end

    it "backfills PDFs checked before a failed attempt when the job retries" do
      first_pdf = product.product_files.alive.pdf.first
      first_pdf.update!(pdf_stamp_enabled: true, stampable_pdf: nil)
      second_pdf = create(:readable_document, link: product, pdf_stamp_enabled: true, stampable_pdf: nil)
      BackfillPdfStampsJob.jobs.clear
      checks = 0
      allow(PdfStampingService).to receive(:can_stamp_file?) do
        checks += 1
        raise "temporary PDF check error" if checks == 2

        true
      end

      expect { described_class.new.perform(product.id, false, true) }.to raise_error("temporary PDF check error")
      expect(first_pdf.reload.stampable_pdf).to be(true)
      expect(second_pdf.reload.stampable_pdf).to be_nil

      described_class.new.perform(product.id, false, true)

      expect(BackfillPdfStampsJob.jobs.map { _1["args"] }).to eq([[product.id]])
    end

    it "skips backfill when a bulk flip finds no stampable PDFs" do
      product.product_files.alive.pdf.each { _1.update!(pdf_stamp_enabled: true) }
      BackfillPdfStampsJob.jobs.clear
      allow(PdfStampingService).to receive(:can_stamp_file?).and_return(false)

      described_class.new.perform(product.id, false, true)

      expect(BackfillPdfStampsJob.jobs).to be_empty
    end
  end
end
