# frozen_string_literal: true

require "spec_helper"

describe FollowFormPauseWarningJob do
  let(:seller) { create(:user) }

  # 120 requests, 36 confirmed: 30%, under the warning rate and over the closing rate.
  def near_the_line!(seller, confirmed: 36)
    now = Time.current
    Follower.insert_all!(Array.new(120) do |i|
      { followed_id: seller.id, email: "w#{i}-#{SecureRandom.hex(4)}@example.com",
        confirmed_at: i < confirmed ? 2.days.ago : nil, created_at: 2.days.ago, updated_at: now }
    end)
  end

  def paid_sale!(seller)
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) { _1.charge_processor_alive_at = Time.current }
    create(:purchase, link: create(:product, user: seller, price_cents: 500), seller:)
  end

  it "warns a seller with a paid sale once, with the evidence in a note" do
    near_the_line!(seller)
    paid_sale!(seller)

    expect do
      described_class.new.perform(seller.id)
      described_class.new.perform(seller.id)
    end.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning).with(seller.id).once

    notes = seller.reload.comments.where(author_name: described_class::WARNING_AUTHOR_NAME)
    expect(notes.count).to eq(1)
    expect(notes.first.content).to include("36 of 120 follow requests", "still open")
    expect(seller).not_to be_flagged_for_fraud
  end

  it "warns again once the last warning is older than the window" do
    near_the_line!(seller)
    paid_sale!(seller)
    seller.comments.create!(author_name: described_class::WARNING_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE,
                            content: "old warning", created_at: Follower::ConfirmRateGate::WINDOW.ago - 1.day)

    expect { described_class.new.perform(seller.id) }.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning)
  end

  it "does not warn a seller already told in this window that the form is paused" do
    near_the_line!(seller)
    paid_sale!(seller)
    seller.comments.create!(author_name: FlagFollowHarvesterJob::NOTICE_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE, content: "closed")

    expect { described_class.new.perform(seller.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning)
  end

  it "does not warn a seller that never sold and was not reviewed" do
    near_the_line!(seller)

    expect { described_class.new.perform(seller.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning)
    expect(seller.reload.comments.where(author_name: described_class::WARNING_AUTHOR_NAME)).not_to exist
  end

  it "warns a verified seller" do
    near_the_line!(seller)
    seller.update!(verified: true)

    expect { described_class.new.perform(seller.id) }.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning)
  end

  it "does not warn when the recount shows the form closed or healthy" do
    paid_sale!(seller)
    near_the_line!(seller, confirmed: 10)
    other = create(:user, verified: true)
    near_the_line!(other, confirmed: 100)

    expect do
      described_class.new.perform(seller.id)
      described_class.new.perform(other.id)
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning)
  end

  it "does not warn a suspended seller" do
    near_the_line!(seller)
    paid_sale!(seller)
    seller.update!(user_risk_state: "suspended_for_fraud")

    expect { described_class.new.perform(seller.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_pause_warning)
  end
end
