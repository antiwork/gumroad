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

  it "restores a Stripe pause without a reason when the seller disconnects" do
    Feature.activate_user(:merchant_migration, owner)
    create(:user_compliance_info, user: owner)
    managed = create(:merchant_account, user: owner, stripe_payouts_disabled_observation_token: SecureRandom.uuid)
    create(:ach_account, user: owner, stripe_connect_account_id: managed.charge_processor_merchant_id)
    owner.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
    expect(linker.link).to eq(:linked)
    allow(Stripe::Account).to receive(:retrieve).with("acct_connect").and_return("payouts_enabled" => true)
    ReconcileStripePayoutsPauseForSellerJob.new.perform(owner.id)
    expect(owner.reload.payouts_paused_internally?).to be(false)
    ReconcileStripePayoutsPauseForSellerJob.clear

    StripeMerchantAccountManager.disconnect(user: owner)

    expect(owner.reload.stripe_account).to eq(managed)
    expect(owner.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_STRIPE)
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
