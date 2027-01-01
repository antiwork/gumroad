# frozen_string_literal: true

require "spec_helper"

describe StripeConnectAccountLinker do
  let(:owner) { create(:user, username: "seller") }
  let(:stripe_account) { Stripe::Account.construct_from(default_currency: "usd", country: "US") }
  let(:linker) { described_class.new(owner:, auth_uid: "acct_connect", stripe_account:) }

  it "queues domain registration after a successful account link" do
    expect(CreateStripeApplePayDomainWorker).to receive(:perform_async).with(owner.id)

    expect(linker.link).to eq(:linked)
    expect(owner.reload.stripe_connect_account.charge_processor_merchant_id).to eq("acct_connect")
  end

  it "queues a payout pause check when the link retires a Gumroad-managed account" do
    managed_account = create(:merchant_account, user: owner)

    expect(linker.link).to eq(:linked)

    expect(managed_account.reload).not_to be_alive
    expect(ReconcileStripePayoutsPauseForSellerJob).to have_enqueued_sidekiq_job(owner.id)
  end

  it "does not queue a payout pause check when no account was retired" do
    expect(linker.link).to eq(:linked)

    expect(ReconcileStripePayoutsPauseForSellerJob.jobs).to be_empty
  end

  it "does not queue domain registration when the account was not linked" do
    allow(linker).to receive(:link_under_lock).and_return(:inactive)
    expect(CreateStripeApplePayDomainWorker).not_to receive(:perform_async)

    expect(linker.link).to eq(:inactive)
  end
end
