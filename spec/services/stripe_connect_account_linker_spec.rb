# frozen_string_literal: true

require "spec_helper"

describe StripeConnectAccountLinker do
  let(:owner) { double(id: 123, subdomain: "seller.gumroad.com") }
  let(:linker) { described_class.new(owner:, auth_uid: "acct_connect", stripe_account: double) }

  before { allow(owner).to receive(:with_lock) { |&block| block.call } }

  it "queues domain registration after a successful account link" do
    allow(linker).to receive(:link_under_lock).and_return(:linked)
    expect(CreateStripeApplePayDomainWorker).to receive(:perform_async).with(123)

    expect(linker.link).to eq(:linked)
  end

  it "does not queue domain registration when the account was not linked" do
    allow(linker).to receive(:link_under_lock).and_return(:inactive)
    expect(CreateStripeApplePayDomainWorker).not_to receive(:perform_async)

    expect(linker.link).to eq(:inactive)
  end
end
