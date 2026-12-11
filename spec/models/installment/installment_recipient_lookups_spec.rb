# frozen_string_literal: true

require "spec_helper"

# Regression coverage for the batch sizes used when resolving a post's non-opener
# audience. These are not arbitrary tuning knobs: an oversized `WHERE id IN (...)` list
# against `purchases` makes MySQL exceed its range-optimizer memory budget, at which point
# it silently discards the primary-key plan and scans the whole table (~327 million rows in
# production). It raises no error and logs no warning, so the only thing that catches a bad
# value is a test that looks at the SQL actually emitted.
describe "Installment non-opener recipient lookups" do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:post) { create(:installment, seller:, link: product) }

  describe "batch size constants" do
    it "keeps the purchases lookup well under the id count where MySQL abandons the primary key" do
      # Measured against a 350k-recipient post on production: at 2,000 ids the plan is
      # still `range` on PRIMARY; by 2,500 it has flipped to a full table scan. Anything
      # at or above that boundary must fail this test.
      expect(Installment::PURCHASE_LOOKUP_BATCH_SIZE).to be <= 2_000
    end

    it "keeps the purchases lookup smaller than the email_infos walk" do
      # The email_infos walk only touches its own table and is safe at a large size. The
      # purchases lookup is the constrained one. Collapsing them back into a single shared
      # constant is what caused the original outage, so assert they stay distinct.
      expect(Installment::PURCHASE_LOOKUP_BATCH_SIZE).to be < Installment::EMAIL_INFO_BATCH_SIZE
    end
  end

  describe "#unopened_recipient_emails" do
    let!(:opened_purchase) { create(:purchase, link: product, email: "opened@example.com") }
    let!(:unopened_purchase) { create(:purchase, link: product, email: "unopened@example.com") }

    before do
      create(:creator_contacting_customers_email_info_opened, installment: post, purchase: opened_purchase)
      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: unopened_purchase)
    end

    it "returns the emails of recipients who were sent the post but never opened it" do
      expect(post.unopened_recipient_emails).to contain_exactly("unopened@example.com")
    end

    it "never puts more purchase ids in one statement than the batch size allows" do
      stub_const("Installment::PURCHASE_LOOKUP_BATCH_SIZE", 1)

      id_list_lengths = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        sql = payload[:sql]
        next unless sql.include?("`purchases`") && sql.include?("`id` IN (")

        id_list_lengths << sql[/`id` IN \(([^)]*)\)/, 1].split(",").length
      end

      begin
        post.unopened_recipient_emails
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(id_list_lengths).to all(be <= Installment::PURCHASE_LOOKUP_BATCH_SIZE)
    end

    it "returns an empty list when the post was never emailed to anyone" do
      expect(create(:installment, seller:, link: product).unopened_recipient_emails).to eq([])
    end
  end

  describe "#unopened_recipient_emails for an Everyone post" do
    let(:post) { create(:audience_post, :published, seller:) }
    let!(:opened_buyer) { create(:purchase, link: product, email: "opened@example.com") }
    let!(:unopened_buyer) { create(:purchase, link: product, email: "unopened@example.com") }
    let!(:follower) { create(:active_follower, user: seller, email: "follower@example.com") }

    before do
      # Only an Everyone post's buyer recipients get email_infos rows, so the sent set is the post's own.
      [opened_buyer, unopened_buyer, follower].each { create(:sent_post_email, post:, email: _1.email) }
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids).with(post.id, deadline: nil)
        .and_return({ purchase_ids: [opened_buyer.id], follower_ids: [], affiliate_ids: [] })
    end

    it "returns everyone the original send reached who has not opened, not only buyers" do
      expect(post.unopened_recipient_emails).to contain_exactly("unopened@example.com", "follower@example.com")
    end

    it "leaves out an audience member the original send never reached" do
      create(:purchase, link: product, email: "joined-later@example.com")

      expect(post.unopened_recipient_emails).not_to include("joined-later@example.com")
    end

    it "excludes an opener the Dynamo item names as a follower" do
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids).with(post.id, deadline: nil)
        .and_return({ purchase_ids: [], follower_ids: [follower.id], affiliate_ids: [] })

      expect(post.unopened_recipient_emails).to contain_exactly("opened@example.com", "unopened@example.com")
    end

    it "excludes an opener the Dynamo item names as an affiliate" do
      affiliate = create(:direct_affiliate, seller:)
      create(:sent_post_email, post:, email: affiliate.affiliate_user.email)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids).with(post.id, deadline: nil)
        .and_return({ purchase_ids: [], follower_ids: [], affiliate_ids: [affiliate.id] })

      expect(post.unopened_recipient_emails).to contain_exactly(
        "opened@example.com", "unopened@example.com", "follower@example.com"
      )
    end

    it "drops a follower who unsubscribed after the send from the resendable set" do
      follower.mark_deleted!

      expect(post.unopened_recipient_emails).to include("follower@example.com")
      expect(post.resendable_to_non_openers_emails).not_to include("follower@example.com")
    end

    it "still reaches a follower who unsubscribed but is also a buyer, as the original send did" do
      create(:purchase, link: product, seller:, email: follower.email)
      RefreshAudienceMemberJob.new.perform(follower.email, seller.id)
      follower.mark_deleted!

      expect(post.resendable_to_non_openers_emails).to include("follower@example.com")
    end
  end

  describe "#opened_non_clicker_emails" do
    let(:post) { create(:audience_post, :published, seller:) }
    let!(:clicker) { create(:purchase, link: product, email: "clicker@example.com") }
    let!(:opener) { create(:purchase, link: product, email: "opener@example.com") }
    let!(:follower) { create(:active_follower, user: seller, email: "follower@example.com") }
    let(:affiliate) { create(:direct_affiliate, seller:) }

    before do
      stub_const("EmailEngagementDynamoStore", EmailEngagementDynamoStore)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids_without_click)
        .with(post.id, deadline: nil)
        .and_return({ purchase_ids: [opener.id], follower_ids: [follower.id], affiliate_ids: [] })
    end

    it "returns the emails of the buyers and followers who opened the email and did not click" do
      expect(post.opened_non_clicker_emails).to contain_exactly("opener@example.com", "follower@example.com")
    end

    it "leaves out the buyer who clicked" do
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids_without_click)
        .with(post.id, deadline: nil)
        .and_return({ purchase_ids: [clicker.id], follower_ids: [], affiliate_ids: [] })

      expect(post.opened_non_clicker_emails).to contain_exactly("clicker@example.com")
    end

    it "returns an affiliate's own email" do
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids_without_click)
        .with(post.id, deadline: nil)
        .and_return({ purchase_ids: [], follower_ids: [], affiliate_ids: [affiliate.id] })

      expect(post.opened_non_clicker_emails).to contain_exactly(affiliate.affiliate_user.email.downcase)
    end

    it "returns nothing when nobody opened" do
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids_without_click)
        .with(post.id, deadline: nil)
        .and_return({ purchase_ids: [], follower_ids: [], affiliate_ids: [] })

      expect(post.opened_non_clicker_emails).to be_empty
    end
  end

  describe "#resendable_to_non_openers?" do
    it "is true for a published Everyone post" do
      expect(create(:audience_post, :published, seller:)).to be_resendable_to_non_openers
    end

    it "stays false for a follower post, whose recipients the resend cannot resolve" do
      expect(create(:follower_post, :published, seller:)).not_to be_resendable_to_non_openers
    end
  end
end
