# frozen_string_literal: true

require "spec_helper"

describe FlagFollowHarvesterJob do
  let(:seller) { create(:user) }

  def harvest!(seller)
    now = Time.current
    Follower.insert_all!(Array.new(120) do |i|
      { followed_id: seller.id, email: "h#{i}-#{SecureRandom.hex(4)}@example.com", confirmed_at: nil,
        created_at: 2.days.ago, updated_at: now }
    end)
  end

  it "flags a seller that never sold and trips the gate for review, with the evidence in the comment" do
    harvest!(seller)

    described_class.new.perform(seller.id)

    expect(seller.reload).to be_flagged_for_fraud
    expect(seller).not_to be_suspended
    comment = seller.comments.last
    expect(comment.author_name).to eq(described_class::AUTHOR_NAME)
    expect(comment.content).to include("0 of 120 follow requests", "never made a paid sale")
  end

  {
    "a suspension" => ->(user) { user.suspend_for_fraud!(author_name: "admin") },
    "a compliance review" => ->(user) { user.mark_compliant!(author_name: "admin") },
    "verification" => ->(user) { user.update!(verified: true) }
  }.each do |decision, apply_decision|
    it "preserves #{decision} committed after the initial seller lookup" do
      harvest!(seller)
      allow(User).to receive(:find_by).with(id: seller.id).and_wrap_original do |lookup, **args|
        stale_seller = lookup.call(**args)
        apply_decision.call(User.find(seller.id))
        stale_seller
      end

      described_class.new.perform(seller.id)

      expect(seller.reload).not_to be_flagged_for_fraud
      expect(seller.comments.where(author_name: described_class::AUTHOR_NAME)).not_to exist
      case decision
      when "a suspension" then expect(seller).to be_suspended_for_fraud
      when "a compliance review" then expect(seller).to be_compliant
      when "verification" then expect(seller).to be_verified
      end
    end
  end

  it "does not flag a verified seller" do
    harvest!(seller)
    seller.update!(verified: true)

    described_class.new.perform(seller.id)

    expect(seller.reload).not_to be_flagged_for_fraud
  end

  it "does not flag a seller that is already in the review queue" do
    harvest!(seller)
    seller.flag_for_fraud!(author_name: "someone")

    expect { described_class.new.perform(seller.id) }.not_to change { seller.reload.comments.count }
  end

  def paid_sale!(seller)
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) { _1.charge_processor_alive_at = Time.current }
    create(:purchase, link: create(:product, user: seller, price_cents: 500), seller:)
    expect(Purchase.where(seller_id: seller.id).successful.where("price_cents > 0")).to exist
  end

  it "does not flag a seller with a paid sale, and tells it once that the form is paused" do
    harvest!(seller)
    paid_sale!(seller)

    expect do
      described_class.new.perform(seller.id)
      described_class.new.perform(seller.id)
    end.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_paused).with(seller.id).once

    expect(seller.reload).not_to be_flagged_for_fraud
    expect(seller).not_to be_suspended
    notes = seller.comments.where(author_name: described_class::NOTICE_AUTHOR_NAME)
    expect(notes.count).to eq(1)
    expect(notes.first.content).to include("0 of 120 follow requests", "the seller was emailed")
  end

  it "tells a seller again within the window when the form closes after we said it was open again" do
    harvest!(seller)
    paid_sale!(seller)
    seller.comments.create!(author_name: described_class::NOTICE_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE,
                            content: "first closure", created_at: 20.days.ago)
    seller.comments.create!(author_name: FollowFormReopenedNoticeJob::REOPENED_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE,
                            content: "open again", created_at: 5.days.ago)

    expect do
      described_class.new.perform(seller.id)
      described_class.new.perform(seller.id)
    end.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_paused).with(seller.id).once
  end

  it "tells a seller with a paid sale again once the last notice is older than the window" do
    harvest!(seller)
    paid_sale!(seller)
    seller.comments.create!(author_name: described_class::NOTICE_AUTHOR_NAME, comment_type: Comment::COMMENT_TYPE_NOTE,
                            content: "old closure", created_at: Follower::ConfirmRateGate::WINDOW.ago - 1.day)

    expect { described_class.new.perform(seller.id) }.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_paused).with(seller.id)
  end

  it "does not email a seller with a paid sale whose form is open" do
    paid_sale!(seller)
    create(:active_follower, user: seller)

    expect { described_class.new.perform(seller.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_paused)
    expect(seller.comments.where(author_name: described_class::NOTICE_AUTHOR_NAME)).not_to exist
  end

  it "does not email a suspended seller with a paid sale" do
    harvest!(seller)
    paid_sale!(seller)
    seller.suspend_for_fraud!(author_name: "admin")

    expect { described_class.new.perform(seller.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :follow_form_paused)
  end

  it "does not flag a seller a human marked compliant, and tells it the form is paused" do
    harvest!(seller)
    seller.mark_compliant!(author_name: "admin")

    expect { described_class.new.perform(seller.id) }.to have_enqueued_mail(ContactingCreatorMailer, :follow_form_paused).with(seller.id)

    expect(seller.reload).to be_compliant
  end

  it "flags a seller whose only sales are free claims" do
    harvest!(seller)
    create(:free_purchase, link: create(:product, user: seller, price_cents: 0), seller:)

    described_class.new.perform(seller.id)

    expect(seller.reload).to be_flagged_for_fraud
  end

  it "leaves a seller whose requests confirm" do
    create(:active_follower, user: seller)

    described_class.new.perform(seller.id)

    expect(seller.reload).not_to be_flagged_for_fraud
  end
end
