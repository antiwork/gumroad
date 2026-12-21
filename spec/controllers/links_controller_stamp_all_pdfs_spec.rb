# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let!(:first_pdf) { create(:readable_document, link: product, stampable_pdf: true) }
  let!(:second_pdf) { create(:readable_document, link: product, stampable_pdf: nil) }
  let!(:unstampable_pdf) { create(:readable_document, link: product, stampable_pdf: false) }
  let!(:text_file) { create(:non_readable_document, link: product) }

  before { sign_in seller }

  def stamp_all(permalink = product.unique_permalink)
    post :stamp_all_pdfs, params: { id: permalink }, as: :json
  end

  it "enables every eligible PDF and starts one checked backfill for the product" do
    stamp_all

    expect(response).to be_successful
    expect(response.parsed_body).to include(
      "success" => true,
      "stamped_count" => 2,
      "already_stamped_count" => 0,
      "unstampable_count" => 1,
    )
    expect(response.parsed_body["stamped_file_ids"]).to contain_exactly(first_pdf.external_id, second_pdf.external_id)
    expect(response.parsed_body["already_stamped_file_ids"]).to eq([])
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(true)
    expect(unstampable_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(text_file.reload.pdf_stamp_enabled?).to be(false)
    expect(BackfillPdfStampsJob.jobs).to be_empty
    expect(PdfUnstampableNotifierJob.jobs.map { _1["args"] }).to eq([[product.id, false, true]])

    allow(PdfStampingService).to receive(:can_stamp_file?).and_return(true)
    PdfUnstampableNotifierJob.drain
    expect(BackfillPdfStampsJob.jobs.map { _1["args"] }).to eq([[product.id]])
  end

  it "is idempotent and does not queue a second backfill" do
    first_pdf.update!(pdf_stamp_enabled: true)
    BackfillPdfStampsJob.jobs.clear

    stamp_all
    PdfUnstampableNotifierJob.jobs.clear
    stamp_all

    expect(response.parsed_body).to include("stamped_count" => 0, "already_stamped_count" => 2)
    expect(response.parsed_body["already_stamped_file_ids"]).to contain_exactly(first_pdf.external_id, second_pdf.external_id)
    expect(PdfUnstampableNotifierJob.jobs).to be_empty
    expect(BackfillPdfStampsJob.jobs).to be_empty
  end

  it "requests backfill even when every newly enabled PDF still needs checking" do
    first_pdf.update!(stampable_pdf: nil)

    stamp_all

    expect(PdfUnstampableNotifierJob.jobs.map { _1["args"] }).to eq([[product.id, false, true]])
  end

  it "rolls flag changes back when scheduling the historical backfill fails" do
    allow(PdfUnstampableNotifierJob).to receive(:perform_in).and_raise(Redis::CannotConnectError)

    expect { stamp_all }.to raise_error(Redis::CannotConnectError)
    expect(first_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(second_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(PdfUnstampableNotifierJob.jobs).to be_empty

    allow(PdfUnstampableNotifierJob).to receive(:perform_in).and_call_original
    stamp_all
    expect(response.parsed_body["stamped_count"]).to eq(2)
  end

  it "leaves another product and a deleted PDF untouched" do
    other_pdf = create(:readable_document, link: create(:product, user: seller))
    deleted_pdf = create(:readable_document, link: product)
    deleted_pdf.mark_deleted!

    stamp_all

    expect(other_pdf.reload.pdf_stamp_enabled?).to be(false)
    expect(deleted_pdf.reload.pdf_stamp_enabled?).to be(false)
  end

  it "refuses a product the seller cannot edit" do
    other_product = create(:product)
    other_pdf = create(:readable_document, link: other_product)

    expect { stamp_all(other_product.unique_permalink) }.to raise_error(ActionController::RoutingError)
    expect(other_pdf.reload.pdf_stamp_enabled?).to be(false)
  end
end
