# frozen_string_literal: true

require "spec_helper"

describe Products::PdfStampingController, type: :controller do
  let(:seller) { create(:user) }
  let(:first_product) { create(:product, user: seller) }
  let(:second_product) { create(:product, user: seller) }
  let!(:first_pdf) { create(:readable_document, link: first_product, stampable_pdf: true) }
  let!(:second_pdf) { create(:readable_document, link: second_product, stampable_pdf: nil) }

  before { sign_in seller }

  it "processes an owned catalog in bounded pages and queues one backfill per changed product" do
    stub_const("Products::PdfStampingController::BATCH_SIZE", 1)
    other_pdf = create(:readable_document, link: create(:product))
    archived_pdf = create(:readable_document, link: create(:product, user: seller, archived: true))

    post :create, as: :json
    first_page = response.parsed_body
    expect(first_page).to include("stamped_count" => 1, "products_changed" => 1, "products_scanned" => 1)
    expect(first_page["next_cursor"]).to be_present

    post :create, params: { cursor: first_page["next_cursor"] }, as: :json
    second_page = response.parsed_body
    expect(second_page).to include("stamped_count" => 1, "products_changed" => 1, "products_scanned" => 1, "next_cursor" => nil)
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(other_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(archived_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(PdfUnstampableNotifierJob.jobs.map { _1["args"].first }).to contain_exactly(first_product.id, second_product.id)
  end

  it "reports already enabled and unstampable PDFs without queueing another backfill" do
    first_pdf.update!(pdf_stamp_enabled: true)
    second_pdf.update!(stampable_pdf: false)
    PdfUnstampableNotifierJob.jobs.clear

    post :create, as: :json

    expect(response.parsed_body).to include(
      "stamped_count" => 0,
      "already_stamped_count" => 1,
      "unstampable_count" => 1,
      "next_cursor" => nil,
    )
    expect(PdfUnstampableNotifierJob.jobs).to be_empty
    run_id = response.parsed_body.fetch("run_id")
    expect(Product::PdfStampingRun.new(seller.id, run_id).failed_ids).to eq([second_product.id])
    expect(PdfStampingSummaryJob.jobs.map { _1["args"] }).to eq([[seller.id, run_id]])
  end

  it "includes unpublished products in the list but skips deleted ones" do
    first_product.unpublish!
    second_product.update!(deleted_at: Time.current)

    post :create, as: :json

    expect(response.parsed_body).to include("stamped_count" => 1, "products_changed" => 1)
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(false)
  end

  it "queues an oversized product separately and leaves later uploads alone" do
    stub_const("Products::PdfStampingController::PDF_BUDGET", 1)
    extra_pdf = create(:readable_document, link: first_product, stampable_pdf: true)

    post :create, as: :json

    expect(response.parsed_body).to include("products_queued" => 1, "stamped_count" => 0, "next_cursor" => first_product.id)
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(false)
    new_pdf = create(:readable_document, link: first_product, stampable_pdf: true)
    StampProductPdfsJob.drain
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(extra_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(new_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(PdfUnstampableNotifierJob.jobs.map { _1["args"].first }).to eq([first_product.id])
  end

  [true, false].each do |can_stamp|
    it "reports skipped PDFs when the other file in a queued product is #{can_stamp ? 'stampable' : 'also unstampable'}" do
      stub_const("Products::PdfStampingController::PDF_BUDGET", 1)
      first_pdf.update!(stampable_pdf: can_stamp)
      create(:readable_document, link: first_product, stampable_pdf: false)

      post :create, as: :json
      run = Product::PdfStampingRun.new(seller.id, response.parsed_body.fetch("run_id"))
      StampProductPdfsJob.drain
      run.finish_pages

      expect(run.failed_ids).to eq([first_product.id])
      expect(run.pending?).to eq(can_stamp)
      expect(PdfStampingSummaryJob.jobs.size).to eq(1)
    end
  end

  it "keeps the same summary across pages" do
    stub_const("Products::PdfStampingController::BATCH_SIZE", 1)
    post :create, as: :json
    page = response.parsed_body
    expect(page["run_id"]).to be_present

    post :create, params: { cursor: page["next_cursor"], run_id: page["run_id"] }, as: :json

    expect(PdfUnstampableNotifierJob.jobs.map { _1["args"].fetch(4) }).to eq([page["run_id"], page["run_id"]])
  end

  it "starts a new page before the next product would exceed the PDF budget" do
    stub_const("Products::PdfStampingController::PDF_BUDGET", 2)
    extra_pdf = create(:readable_document, link: first_product, stampable_pdf: true)

    post :create, as: :json

    expect(response.parsed_body).to include("stamped_count" => 2, "next_cursor" => first_product.id)
    expect(extra_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(false)
  end

  it "continues after one product fails to save" do
    service = instance_double(Product::StampAllPdfs)
    allow(Product::StampAllPdfs).to receive(:new).and_call_original
    allow(Product::StampAllPdfs).to receive(:new).with(first_product).and_return(service)
    allow(service).to receive(:perform).and_raise(ActiveRecord::RecordInvalid.new(first_pdf))
    expect(ErrorNotifier).to receive(:notify).with(an_instance_of(ActiveRecord::RecordInvalid), product_id: first_product.id)

    post :create, as: :json

    expect(response.parsed_body).to include("products_failed" => 1, "products_changed" => 1, "next_cursor" => nil)
    run_id = response.parsed_body.fetch("run_id")
    expect(Product::PdfStampingRun.new(seller.id, run_id).failed_ids).to eq([first_product.id])
    expect(PdfStampingSummaryJob.jobs.map { _1["args"] }).to eq([[seller.id, run_id]])
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(true)
  end

  it "rejects a malformed cursor before changing files" do
    post :create, params: { cursor: "1 OR 1=1" }, as: :json

    expect(response).to have_http_status(:bad_request)
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(false)
  end
end
