# frozen_string_literal: true

require "spec_helper"

describe ChargeProcessorOrderAlreadyCapturedError do
  it "is a ChargeProcessorInvalidRequestError so charge rescue sites keep their handling" do
    expect(described_class.ancestors).to include(ChargeProcessorInvalidRequestError)
  end

  it "keeps the PayPal issue as its processor error code" do
    error = described_class.new("Failed PayPal capture order: order already captured", processor_error_code: "ORDER_ALREADY_CAPTURED")
    expect(error.processor_error_code).to eq("ORDER_ALREADY_CAPTURED")
  end
end
