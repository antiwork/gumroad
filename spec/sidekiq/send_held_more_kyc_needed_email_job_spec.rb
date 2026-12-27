# frozen_string_literal: true

require "spec_helper"

describe SendHeldMoreKycNeededEmailJob do
  let(:user) { create(:user) }
  let!(:request) do
    create(:user_compliance_info_request, user:, field_needed: "directors.email", email_held_until: 1.minute.ago.to_i)
  end

  def stub_reconcile(result)
    allow(StripeMerchantAccountManager).to receive(:reconcile_live_business_type).with(user).and_return(result)
  end

  it "sends nothing and leaves Stripe alone when the held requests are closed" do
    request.mark_provided!
    expect(StripeMerchantAccountManager).not_to receive(:reconcile_live_business_type)

    expect { described_class.new.perform(user.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)
  end

  it "sets the type back and checks again later when Stripe still has the wrong type" do
    stub_reconcile(true)

    expect { described_class.new.perform(user.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)

    expect(request.reload).to be_email_held
    expect(described_class).to have_enqueued_sidekiq_job(user.id, true).in(30.minutes)
  end

  it "emails the fields that are still open, once" do
    stub_reconcile(false)
    create(:user_compliance_info_request, user:, field_needed: "interv_abc.other.support")

    expect { described_class.new.perform(user.id) }
      .to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed).with(user.id, ["directors.email"]).once
    expect(request.reload.emails_sent_at.size).to eq(1)

    expect { described_class.new.perform(user.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)
  end

  it "emails after the second wait without another repair" do
    expect(StripeMerchantAccountManager).not_to receive(:reconcile_live_business_type)

    expect { described_class.new.perform(user.id, true) }.to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)
  end

  it "does not send a second email for requests that were emailed when they opened" do
    request.record_email_sent!

    expect { described_class.new.perform(user.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)
  end

  it "sends nothing to a seller whose account is no longer active" do
    user.update!(deleted_at: Time.current)

    expect { described_class.new.perform(user.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :more_kyc_needed)
  end
end
