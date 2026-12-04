# frozen_string_literal: true

require "spec_helper"

describe InvoicePdfGenerator do
  it "builds the address block from the checkout fields when there is no billing detail" do
    purchase = create(:purchase, full_name: "Ada Buyer", street_address: "1 Main St", city: "Springfield", state: "", zip_code: "62701", country: "United States")
    captured = nil
    allow(InvoicePresenter).to receive(:new) { |_chargeable, **kwargs| captured = kwargs; instance_double(InvoicePresenter) }
    allow(ApplicationController).to receive(:render).and_return("<html></html>")
    allow(PDFKit).to receive(:new).and_return(instance_double(PDFKit, to_pdf: "%PDF"))

    expect(described_class.new(purchase).call).to eq("%PDF")
    expect(captured[:address_fields]).to eq(full_name: "Ada Buyer", street_address: "1 Main St", city: "Springfield", state: nil, zip_code: "62701", country: "United States")
    expect(captured[:business_name]).to be_nil
  end
end
