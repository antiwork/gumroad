# frozen_string_literal: true

require "spec_helper"

describe ChargeProcessorOrderNotFoundError do
  it "is a ChargeProcessorError but not an InvalidRequestError: the order is gone, the request was not refused" do
    expect(described_class.ancestors).to include(ChargeProcessorError)
    expect(described_class.ancestors).not_to include(ChargeProcessorInvalidRequestError)
  end
end
