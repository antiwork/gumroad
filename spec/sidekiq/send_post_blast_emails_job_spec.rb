# frozen_string_literal: true

require "spec_helper"

describe SendPostBlastEmailsJob, :freeze_time do
  include Rails.application.routes.url_helpers, ActionView::Helpers::SanitizeHelper
  _routes.default_url_options = Rails.application.config.action_mailer.default_url_options

  before do
    @seller = create(:named_user)

    # Since secure_external_id changes on each call, we need to mock it to get a consistent value
    allow_any_instance_of(Purchase).to receive(:secure_external_id) do |purchase, scope:|
      "sample-secure-id-#{scope}-#{purchase.id}"
    end
  end

  let(:basic_post_with_audience) do
    post = create(:audience_post, :published, seller: @seller)
    create(:active_follower, user: @seller)
    post
  end

  # Asserted on the options rather than on behaviour because SidekiqUniqueJobs is disabled outright
  # in test (`config.enabled = !Rails.env.test?`), so a re-enqueue succeeds here either way. A
  # stranded digest silently drops every later `perform_async` for the blast, which is what made
  # resuming a hard-killed blast a no-op (gumroad-private#1816).
  it "declares no unique lock, so a stranded digest cannot suppress a resume" do
    expect(described_class.get_sidekiq_options).not_to have_key("lock")
  end

  describe "#perform" do
    # The `started_at` stamp is a write that lands immediately before the audience
    # filter, and mysql2_proxy routes reads to the primary for proxy_delay after a
    # write — so without an explicit reading role the most expensive query in the
    # job runs on the primary on every first attempt.
    it "loads the audience on the replica despite the started_at write" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      allow(ApplicationRecord).to receive(:replica_roles_configured?).and_return(true)
      current_role = nil
      allow(ApplicationRecord).to receive(:connected_to).and_wrap_original do |_method, **options, &block|
        previous = current_role
        current_role = options[:role]
        block.call
      ensure
        current_role = previous
      end
      roles = []
      %i[load_audience_members remove_members_without_email].each do |phase|
        allow_any_instance_of(described_class).to receive(phase).and_wrap_original do |method, *args|
          roles << [phase, current_role]
          method.call(*args)
        end
      end

      described_class.new.perform(blast.id)

      expect(roles).to eq([[:load_audience_members, :reading], [:remove_members_without_email, :reading]])
      expect(current_role).to be_nil
    end

    it "ends a blast whose post was deleted" do
      basic_post_with_audience.mark_deleted!
      blast = create(:blast, :just_requested, post: basic_post_with_audience)

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload).to have_attributes(started_at: nil, completed_at: nil, delivery_count: 0)
      expect(blast.expired_at).to be_within(5.seconds).of(Time.current)
      expect(blast.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect(blast.delivery_status).to eq("expired")
    end

    it "ends a blast whose post was unpublished" do
      basic_post_with_audience.update!(published_at: nil)
      blast = create(:blast, :just_requested, post: basic_post_with_audience)

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect(blast.delivery_status).to eq("expired")
    end

    it "ends a blast whose post had its emails turned off" do
      basic_post_with_audience.update!(send_emails: false, shown_on_profile: true)
      blast = create(:blast, :just_requested, post: basic_post_with_audience)

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect(blast.delivery_status).to eq("expired")
    end

    # The deferred copy of a blast is the case that guarantees hours between the request and this
    # run, so a post edited or deleted in that window strands the blast.
    it "ends the deferred copy of a blast whose post was deleted before the deferred run" do
      blast = create(:blast, :just_requested, requested_at: 1.day.ago, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.hour.ago.iso8601)
      basic_post_with_audience.mark_deleted!

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(described_class.jobs.count { _1["args"] == [blast.id] }).to eq(0)
      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id), RedisKey.blast_quota_admitted(blast.id)) if blast
    end

    it "gives back the daily large-send slot a blast that never delivered still holds" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      basic_post_with_audience.update!(send_emails: false, shown_on_profile: true)

      described_class.new.perform(blast.id)

      expect($redis.exists?(slot_key)).to eq(false)
    ensure
      $redis.del(slot_key) if blast
    end

    it "ends the blast, keeps its slot and clears its sending state when the pending count cannot be read" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      $redis.set(RedisKey.blast_audience_snapshot(blast.id), "[]")
      basic_post_with_audience.mark_deleted!
      allow($redis).to receive(:exists?).and_call_original
      allow($redis).to receive(:exists?).with(RedisKey.blast_pending_recipients(blast.id)).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)

      described_class.new.perform(blast.id)

      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_POST_REMOVED)
      expect($redis.get(slot_key)).to eq("post_blast:#{blast.id}")
      expect($redis.exists?(RedisKey.blast_audience_snapshot(blast.id))).to eq(false)
      expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Redis::CannotConnectError), blast_id: blast.id)
    ensure
      $redis.del(slot_key, RedisKey.blast_audience_snapshot(blast.id)) if blast
    end

    it "leaves the expired quota decision of a writer that ended the blast after this copy loaded it" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      admitted_key = RedisKey.blast_quota_admitted(blast.id)
      basic_post_with_audience.mark_deleted!
      allow(PostEmailBlast).to receive(:find).and_wrap_original do |original, *args|
        original.call(*args).tap do
          $redis.set(admitted_key, described_class::EXPIRED_QUOTA_DECISION)
          PostEmailBlast.expire(blast.id, reason: PostEmailBlast::EXPIRY_QUOTA)
        end
      end

      described_class.new.perform(blast.id)

      expect(blast.reload.expiry_reason).to eq(PostEmailBlast::EXPIRY_QUOTA)
      expect($redis.get(admitted_key)).to eq(described_class::EXPIRED_QUOTA_DECISION)
    ensure
      $redis.del(admitted_key) if blast
    end

    it "keeps the slot and the delivered count of a blast that had already sent" do
      blast = create(:blast, post: basic_post_with_audience, requested_at: 1.day.ago, started_at: 1.day.ago,
                             first_email_delivered_at: 1.day.ago, last_email_delivered_at: 1.day.ago, delivery_count: 12)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      basic_post_with_audience.mark_deleted!

      described_class.new.perform(blast.id)

      expect(blast.reload).to have_attributes(completed_at: nil, delivery_count: 12, expiry_reason: PostEmailBlast::EXPIRY_POST_REMOVED)
      expect($redis.get(slot_key)).to eq("post_blast:#{blast.id}")
    ensure
      $redis.del(slot_key) if blast
    end

    it "leaves a completed blast alone even when its post is gone" do
      blast = create(:blast, post: basic_post_with_audience, completed_at: Time.current)
      basic_post_with_audience.mark_deleted!

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload.expired_at).to be_nil
    end

    it "does not send a has-opened email whose openers fell below the floor by send time" do
      product = create(:product, user: @seller)
      openers = create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE - 1, link: product)
      create(:purchase, link: product)
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload.delivery_status).to eq("too_few_recipients")
    end

    it "finishes a has-opened email below the floor that may already have reached someone" do
      product = create(:product, user: @seller)
      openers = create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE - 1, link: product)
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      blast = create(:blast, :just_requested, post:)
      # A prior attempt handed this one to the provider and died before stamping the blast.
      SentPostEmail.create!(post:, email: openers.first.email)

      described_class.new.perform(blast.id)

      expect_sent_count openers.size - 1
      expect(blast.reload.expired_at).to be_nil
    end

    it "does not send a has-opened email below the floor that another copy of the job already expired" do
      product = create(:product, user: @seller)
      openers = create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE - 1, link: product)
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      blast = create(:blast, :just_requested, post:)
      # The other copy expires the blast after this one passed the guard at the top of perform.
      allow(PostEmailBlast).to receive(:expire).and_wrap_original do |original, *args, **kwargs|
        PostEmailBlast.where(id: blast.id).update_all(expired_at: Time.current, expiry_reason: PostEmailBlast::EXPIRY_TOO_FEW_RECIPIENTS)
        original.call(*args, **kwargs)
      end

      described_class.new.perform(blast.id)

      expect_sent_count 0
    end

    it "stores whether a has-opened email's delivery counts are withheld against the audience it goes to, counted in SQL" do
      product = create(:product, user: @seller)
      openers = create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE, link: product)
      create_list(:purchase, 2, link: product)
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      blast = create(:blast, :just_requested, post:, started_at: Time.current)
      travel 1.minute
      # Bought after the send started, so outside the audience it went to.
      create_list(:purchase, 3, link: product)
      # Elasticsearch has not indexed the two buyers who did not open yet.
      allow(AudienceMember).to receive(:filter_count).and_return(openers.size)
      expect(ErrorNotifier).not_to receive(:notify)

      described_class.new.perform(blast.id)

      expect_sent_count openers.size
      expect(post.reload.json_data).to include("delivery_counts_withheld" => true)
    end

    it "shows a has-opened email's delivery counts when SQL counts enough buyers left out, whatever Elasticsearch says" do
      product = create(:product, user: @seller)
      openers = create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE, link: product)
      create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE, link: product)
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      # Elasticsearch has indexed only one of the buyers who did not open.
      allow(AudienceMember).to receive(:filter_count) { |params:, **| params.key?(:include_emails) ? openers.size : openers.size + 1 }
      expect(ErrorNotifier).not_to receive(:notify)

      described_class.new.perform(create(:blast, :just_requested, post:).id)

      expect_sent_count openers.size
      expect(post.reload.json_data).to include("delivery_counts_withheld" => false)
    end

    it "withholds a has-opened email's delivery counts without an error report when the decision runs out of time" do
      product = create(:product, user: @seller)
      openers = create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE, link: product)
      create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE, link: product)
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      $redis.set(RedisKey.behavior_decision_max_execution_time_seconds, 7)
      allow(WithMaxExecutionTime).to receive(:timeout_queries).and_call_original
      allow(AudienceMember).to receive(:filter).and_wrap_original do |original, **kwargs|
        raise WithMaxExecutionTime::QueryTimeoutError, "Query took more than 7 seconds" unless kwargs[:with_ids]

        original.call(**kwargs)
      end
      expect(ErrorNotifier).not_to receive(:notify)

      described_class.new.perform(create(:blast, :just_requested, post:).id)

      expect_sent_count openers.size
      expect(post.reload.json_data).to include("delivery_counts_withheld" => true)
      expect(WithMaxExecutionTime).to have_received(:timeout_queries).with(seconds: 7)
    end

    it "decides a has-not-clicked email nobody clicked from the audience it loaded" do
      product = create(:product, user: @seller)
      create_list(:purchase, Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE, link: product)
      clicked_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:clicked_recipient_purchase_ids).with(clicked_post.id).and_return([])
      post = create(:seller_post, :published, seller: @seller, not_clicked_post_id: clicked_post.external_id)
      allow(AudienceMember).to receive(:filter).and_call_original

      described_class.new.perform(create(:blast, :just_requested, post:).id)

      # Only the recipient load and the send-time recheck, which both pass `with_ids:`, query the audience.
      expect(AudienceMember).not_to have_received(:filter).with(hash_excluding(:with_ids))
      expect(post.reload.json_data).to include("delivery_counts_withheld" => false)
    end

    describe "after the seller's newsletter moved to Feature announcements" do
      # The audience subscribed before the newsletter retired.
      before do
        basic_post_with_audience
        create(:active_follower, user: @seller)
        FeatureAnnouncementNewsletterCutover.create!(seller: @seller, state: "retired", cutoff_at: 1.day.ago, retired_at: Time.current)
      end

      it "skips audience posts and records why the blast expired" do
        blast = create(:blast, :just_requested, post: basic_post_with_audience)

        described_class.new.perform(blast.id)

        expect_sent_count 0
        expect(blast.reload.attributes.slice("expiry_reason", "started_at")).to eq("expiry_reason" => "newsletter_retired", "started_at" => nil)
        expect(blast.delivery_status).to eq("stopped")
      end

      it "stops an inline send at the next provider handoff once the newsletter retires mid-send" do
        FeatureAnnouncementNewsletterCutover.update_all(state: "migrated")
        blast = create(:blast, :just_requested, post: basic_post_with_audience)
        job = described_class.new
        allow(job).to receive(:recipients_slice_size).and_return(1)
        allow(job).to receive(:send_provider_slice).and_wrap_original do |method, **args|
          method.call(**args)
          blast.update_columns(first_email_delivered_at: Time.current, delivery_count: 1) # the provider's delivery event
          FeatureAnnouncementNewsletterCutover.update_all(state: "retired")
        end
        Feature.activate(:auto_resume_stalled_post_blasts)

        job.perform(blast.id)

        expect_sent_count 1
        expect(blast.reload.attributes.slice("expiry_reason", "completed_at", "delivery_count"))
          .to eq("expiry_reason" => "newsletter_retired", "completed_at" => nil, "delivery_count" => 1)
        expect(blast.delivery_status).to eq("stopped")
        expect(blast.remaining_recipient_count).to be_nil
        expect(AlertOnStalledPostEmailBlastsJob.auto_resume_eligible?(blast)).to be(false)
      ensure
        Feature.deactivate(:auto_resume_stalled_post_blasts)
      end

      it "still sends product posts to customers" do
        product = create(:product, user: @seller)
        create(:purchase, link: product, email: "customer@example.com")
        post = create(:product_post, :published, link: product, bought_products: [product.unique_permalink])

        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 1
        expect_sent_email "customer@example.com"
      end
    end

    it "records how many recipients it still owes, and clears the count when it finishes" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      pending_key = RedisKey.blast_pending_recipients(blast.id)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload.completed_at).to be_present
      expect($redis.exists?(pending_key)).to be(false)
    end

    it "leaves the owed count positive through the stalled-blast scan window when the send dies before the provider call" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      pending_key = RedisKey.blast_pending_recipients(blast.id)
      expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

      expect { described_class.new.perform(blast.id) }.to raise_error(StandardError, "API failure")

      expect($redis.get(pending_key).to_i).to eq(1)
      expect($redis.ttl(RedisKey.blast_audience_snapshot(blast.id))).to be_between(
        13.days.to_i,
        AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i
      ).inclusive
      expect($redis.ttl(pending_key)).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
      expect(described_class.fully_delivered?(blast.reload)).to be(false)
    end

    it "records when blast started processing" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      described_class.new.perform(blast.id)

      expect(blast.reload.started_at).to be_present
    end

    it "does not email the same recipients twice, when the post has been published twice" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      described_class.new.perform(blast.id)

      expect_sent_count 1
      recipient_email = basic_post_with_audience.seller.followers.first.email
      expect(PostSendgridApi.mails.keys).to eq([recipient_email])

      PostSendgridApi.mails.clear
      blast_2 = create(:blast, :just_requested, post: basic_post_with_audience)
      described_class.new.perform(blast_2.id)
      expect_sent_count 0
    end

    context "for different post types" do
      before do
        @products = []
        @products << create(:product, user: @seller, name: "Product one")
        @products << create(:product, user: @seller, name: "Product two")
        category = create(:variant_category, link: @products[0])
        @variants = create_list(:variant, 2, variant_category: category)
        @products << create(:product, :is_subscription, user: @seller, name: "Product three")

        @sales = []
        @sales << create(:purchase, link: @products[0])
        @sales << create(:purchase, link: @products[1], email: @sales[0].email)
        @sales << create(:purchase, link: @products[0])
        @sales << create(:purchase, link: @products[1], variant_attributes: [@variants[0]])
        @sales << create(:purchase, link: @products[1], variant_attributes: [@variants[1]])
        @sales << create(:membership_purchase, link: @products[2])

        @followers = []
        @followers << create(:active_follower, user: @seller)
        @followers << create(:active_follower, user: @seller, email: @sales[0].email)

        @affiliates = []
        @affiliates << create(:direct_affiliate, seller: @seller, send_posts: true)
        @affiliates[0].products << @products[0]
        @affiliates[0].products << @products[1]

        # Basic check for working recipient filtering.
        # The details of it are tested in the Installment model specs.
        create(:deleted_follower, user: @seller)
        create(:purchase, link: @products[0], can_contact: false)
        create(:direct_affiliate, seller: @seller, send_posts: false).products << @products[0]
        create(:membership_purchase, email: @sales[5].email, link: @products[2], subscription: @sales[5].subscription, is_original_subscription_purchase: false)
      end

      it "when product_type? is true, it sends the expected emails" do
        post = create(:product_post, :published, link: @products[0], bought_products: [@products[0].unique_permalink])
        blast = create(:blast, :just_requested, post:)
        expect do
          described_class.new.perform(blast.id)
        end.to change { UrlRedirect.count }.by(2)

        expect_sent_count 2

        expect_sent_email @sales[0].email, content_match: [
          /because you've purchased.*#{post.purchase_url_redirect(@sales[0]).download_page_url}.*#{@products[0].name}/,
          /#{unsubscribe_purchase_url(@sales[0].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
        expect_sent_email @sales[2].email, content_match: [
          /because you've purchased.*#{post.purchase_url_redirect(@sales[2]).download_page_url}.*#{@products[0].name}/,
          /#{unsubscribe_purchase_url(@sales[2].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
      end

      it "when product_type? is true and not_bought_products filter is present it sends the expected emails" do
        post = create(:product_post, :published, link: @products[0], not_bought_products: [@products[0].unique_permalink])
        blast = create(:blast, :just_requested, post:)
        expect do
          described_class.new.perform(blast.id)
        end.to change { UrlRedirect.count }.by(3)

        expect_sent_count 3

        expect_sent_email @sales[3].email, content_match: [
          /because you've purchased.*#{post.purchase_url_redirect(@sales[3]).download_page_url}.*#{@products[1].name}/,
          /#{unsubscribe_purchase_url(@sales[3].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
        expect_sent_email @sales[4].email, content_match: [
          /because you've purchased.*#{post.purchase_url_redirect(@sales[4]).download_page_url}.*#{@products[1].name}/,
          /#{unsubscribe_purchase_url(@sales[4].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
        expect_sent_email @sales[5].email, content_match: [
          /because you've purchased.*#{post.purchase_url_redirect(@sales[5]).download_page_url}.*#{@products[2].name}/,
          /#{unsubscribe_purchase_url(@sales[5].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
      end

      it "when variant_type? is true, it sends the expected emails" do
        post = create(:variant_post, :published, link: @products[1], base_variant: @variants[0], bought_variants: [@variants[0].external_id])
        blast = create(:blast, :just_requested, post:)

        expect do
          described_class.new.perform(blast.id)
        end.to change { UrlRedirect.count }.by(1)

        expect_sent_count 1
        expect_sent_email @sales[3].email, content_match: [
          /because you've purchased.*#{post.purchase_url_redirect(@sales[3]).download_page_url}.*#{@products[1].name}/,
          /#{unsubscribe_purchase_url(@sales[3].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
      end

      it "when seller_type? is true, it sends the expected emails" do
        post = create(:seller_post, :published, seller: @seller)
        blast = create(:blast, :just_requested, post:)
        described_class.new.perform(blast.id)

        expect_sent_count 5
        [1, 2, 3, 4, 5].each do |sale_index|
          expect_sent_email @sales[sale_index].email, content_match: [
            /because you've purchased a product from #{@seller.name}/,
            /#{unsubscribe_purchase_url(@sales[sale_index].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
          ]
        end
      end

      it "when follower_type? is true, it sends the expected emails" do
        post = create(:follower_post, :published, seller: @seller)
        blast = create(:blast, :just_requested, post:)
        described_class.new.perform(blast.id)

        expect_sent_count 2
        @followers.each do |follower|
          expect_sent_email follower.email, content_match: [
            /#{cancel_follow_url(follower.external_id)}.*Unsubscribe/
          ]
        end
      end

      it "when affiliate_type? is true, it sends the expected emails" do
        post = create(:affiliate_post, :published, seller: @seller, affiliate_products: [@products[0].unique_permalink])
        blast = create(:blast, :just_requested, post:)
        described_class.new.perform(blast.id)

        expect_sent_count 1
        expect_sent_email @affiliates[0].affiliate_user.email, content_match: [
          /#{unsubscribe_posts_affiliate_url(@affiliates[0].external_id)}.*Unsubscribe/
        ]
      end

      it "when audience_type? is true, it sends the expected emails" do
        post = create(:audience_post, :published, seller: @seller)
        blast = create(:blast, :just_requested, post:)
        described_class.new.perform(blast.id)

        expect_sent_count 7
        [0, 1].each do |follower_index|
          expect_sent_email @followers[follower_index].email, content_match: [
            /#{cancel_follow_url(@followers[follower_index].external_id)}.*Unsubscribe/
          ]
        end
        expect_sent_email @affiliates[0].affiliate_user.email, content_match: [
          /#{unsubscribe_posts_affiliate_url(@affiliates[0].external_id)}.*Unsubscribe/
        ]
        [2, 3, 4, 5].each do |sale_index|
          expect_sent_email @sales[sale_index].email, content_match: [
            /#{unsubscribe_purchase_url(@sales[sale_index].secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
          ]
        end
      end
    end

    describe "footer reason" do
      let(:product) { create(:product, user: @seller, name: "Product one") }

      [MailerInfo::EMAIL_PROVIDER_SENDGRID, MailerInfo::EMAIL_PROVIDER_RESEND].each do |provider|
        context "when sent through #{provider}" do
          let(:api) { provider == MailerInfo::EMAIL_PROVIDER_RESEND ? PostResendApi : PostSendgridApi }

          before do
            allow(PostEmailApi).to receive(:provider_for).and_return(provider)
            PostResendApi.mails.clear
          end

          def content_for(email) = api.mails.fetch(email)[:content]
          def send_blast(post) = described_class.new.perform(create(:blast, :just_requested, post:).id)

          it "tells a free buyer they got a product and a paying buyer they purchased one" do
            paid = create(:purchase, link: product)
            free = create(:free_purchase, link: product)
            send_blast(create(:seller_post, :published, seller: @seller))

            expect(content_for(paid.email)).to include("You've received this email because you've purchased a product from #{@seller.name}.")
            expect(content_for(free.email)).to include("You've received this email because you got a product from #{@seller.name}.")
            expect(content_for(free.email)).not_to include("purchased")
          end

          it "tells a free buyer of a product post they got the product" do
            free = create(:free_purchase, link: product)
            send_blast(create(:product_post, :published, link: product, bought_products: [product.unique_permalink]))

            expect(content_for(free.email)).to match(/because you got <a href="[^"]+">#{product.name}<\/a>\./)
          end

          it "names the follow in a follower post" do
            follower = create(:active_follower, user: @seller)
            send_blast(create(:follower_post, :published, seller: @seller))

            expect(content_for(follower.email)).to include("You've received this email because you follow #{@seller.name}.")
          end

          it "names the affiliation in an affiliate post" do
            affiliate = create(:direct_affiliate, seller: @seller, send_posts: true)
            affiliate.products << product
            send_blast(create(:affiliate_post, :published, seller: @seller, affiliate_products: [product.unique_permalink]))

            expect(content_for(affiliate.affiliate_user.email)).to include("You've received this email because you're an affiliate of #{@seller.name}.")
          end

          it "states each recipient's own reason in an audience post" do
            follower = create(:active_follower, user: @seller)
            affiliate = create(:direct_affiliate, seller: @seller, send_posts: true)
            affiliate.products << product
            paid = create(:purchase, link: product)
            free = create(:free_purchase, link: product)
            send_blast(create(:audience_post, :published, seller: @seller))

            expect(content_for(follower.email)).to include("You've received this email because you follow #{@seller.name}.")
            expect(content_for(affiliate.affiliate_user.email)).to include("You've received this email because you're an affiliate of #{@seller.name}.")
            expect(content_for(paid.email)).to include("You've received this email because you've purchased a product from #{@seller.name}.")
            expect(content_for(free.email)).to include("You've received this email because you got a product from #{@seller.name}.")
          end
        end
      end
    end

    describe "recipients who left the audience before the provider handoff" do
      # `update_column` stands in for an eligibility change landing without the audience row
      # being rebuilt (the projection converges out of band), then the assertion pins that the
      # row really is stale — otherwise the examples would pass on a rebuilt row.
      def leave_audience(purchase, **changes)
        purchase.update_columns(**changes)
        expect(AudienceMember.find_by!(seller_id: @seller.id, email: purchase.email).details["purchases"].pluck("id")).to include(purchase.id)
      end

      it "drops a customer whose purchase opted out after the row was built" do
        opted_out = create(:purchase, :from_seller, seller: @seller)
        still_contactable = create(:purchase, :from_seller, seller: @seller)
        leave_audience(opted_out, can_contact: false)

        post = create(:seller_post, :published, seller: @seller)
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 1
        expect_sent_email still_contactable.email
      end

      it "drops a customer whose purchase was refunded after the row was built" do
        refunded = create(:purchase, :from_seller, seller: @seller)
        leave_audience(refunded, stripe_refunded: true)

        post = create(:seller_post, :published, seller: @seller)
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 0
      end

      it "keeps a follower who also holds a purchase that left the audience" do
        follower = create(:active_follower, user: @seller)
        leave_audience(create(:purchase, :from_seller, seller: @seller, email: follower.email), can_contact: false)

        post = create(:audience_post, :published, seller: @seller)
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 1
        expect_sent_email follower.email
      end

      it "drops a targeted purchase even when an unrelated purchase is still eligible" do
        product_a = create(:product, user: @seller)
        product_b = create(:product, user: @seller)
        targeted = create(:purchase, :from_seller, seller: @seller, link: product_a)
        create(:purchase, :from_seller, seller: @seller, link: product_b, email: targeted.email)
        leave_audience(targeted, can_contact: false)

        post = create(:product_post, :published, seller: @seller, link: product_a, bought_products: [product_a.unique_permalink])
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 0
      end

      it "still sends a product post whose audience is not_bought_products of that product" do
        excluded = create(:product, user: @seller)
        other = create(:product, user: @seller)
        buyer = create(:purchase, :from_seller, seller: @seller, link: other)
        create(:purchase, :from_seller, seller: @seller, link: excluded)

        post = create(:product_post, :published, seller: @seller, link: excluded, not_bought_products: [excluded.unique_permalink])
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 1
        expect_sent_email buyer.email
      end

      it "prepares the surviving matching purchase when the original one left the audience" do
        surviving = create(:purchase, :from_seller, seller: @seller)
        later = create(:purchase, :from_seller, seller: @seller, email: surviving.email)
        leave_audience(later, can_contact: false)

        post = create(:seller_post, :published, seller: @seller)
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 1
        expect_sent_email surviving.email, content_match: [
          /#{unsubscribe_purchase_url(surviving.secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/
        ]
      end

      describe "replacement purchase selection" do
        def opt_out_after_selection(job, purchase)
          allow(job).to receive(:send_members).and_wrap_original do |method, members|
            expect(members.sole.purchase_id).to eq(purchase.id)
            leave_audience(purchase, can_contact: false)
            method.call(members)
          end
        end

        it "uses the qualifying purchase for links and personalization when the newest purchase opts out" do
          product = create(:product, user: @seller)
          email = "buyer@example.com"
          create(:purchase, link: product, email:, price_cents: 500, full_name: "Excluded Buyer")
          qualifying = create(:purchase, link: product, email:, price_cents: 10_000, full_name: "Qualifying Buyer")
          newest = create(:purchase, link: product, email:, price_cents: 10_000, full_name: "Optedout Buyer")
          post = create(:product_post, :published, seller: @seller, link: product,
                                                   bought_products: [product.unique_permalink], paid_more_than_cents: 5_000, message: "Hello {{first_name}}")
          job = described_class.new
          opt_out_after_selection(job, newest)

          job.perform(create(:blast, :just_requested, post:).id)

          expect_sent_count 1
          expect_sent_email email, content_match: [
            /#{unsubscribe_purchase_url(qualifying.secure_external_id(scope: "unsubscribe"))}.*Unsubscribe/,
            /Hello Qualifying/,
          ]
          expect(UrlRedirect.find_by!(installment: post).purchase_id).to eq(qualifying.id)
        end

        it "chooses the highest qualifying purchase id when multiple purchases survive" do
          email = "buyer@example.com"
          create(:purchase, :from_seller, seller: @seller, email:)
          qualifying = create(:purchase, :from_seller, seller: @seller, email:)
          newest = create(:purchase, :from_seller, seller: @seller, email:)
          post = create(:seller_post, :published, seller: @seller)
          job = described_class.new
          opt_out_after_selection(job, newest)

          job.perform(create(:blast, :just_requested, post:).id)

          expect_sent_count 1
          expect(PostSendgridApi.mails.fetch(email)[:custom_args]["purchase_id"]).to eq(qualifying.id.to_s)
        end

        it "does not replace a purchase with one acquired after the audience cutoff" do
          email = "buyer@example.com"
          original = create(:purchase, :from_seller, seller: @seller, email:, created_at: 2.hours.ago)
          @seller.audience_members.find_by!(email:).update_column(:created_at, 2.hours.ago)
          create(:purchase, :from_seller, seller: @seller, email:)
          post = create(:seller_post, :published, seller: @seller)
          blast = create(:blast, :just_requested, post:, started_at: 1.hour.ago)
          job = described_class.new
          opt_out_after_selection(job, original)

          job.perform(blast.id)

          expect_sent_count 0
          expect(blast.reload.completed_at).to be_present
        end
      end

      it "drops a follower whose remaining purchases no longer match an audience post filter" do
        product_a = create(:product, user: @seller)
        product_b = create(:product, user: @seller)
        follower = create(:active_follower, user: @seller)
        targeted = create(:purchase, :from_seller, seller: @seller, link: product_a, email: follower.email)
        create(:purchase, :from_seller, seller: @seller, link: product_b, email: follower.email)
        leave_audience(targeted, can_contact: false)

        post = create(:audience_post, :published, seller: @seller, bought_products: [product_a.unique_permalink])
        described_class.new.perform(create(:blast, :just_requested, post:).id)

        expect_sent_count 0
      end

      it "excludes already-skipped recipients from a parent retry's published pending count" do
        opted_out = create(:purchase, :from_seller, seller: @seller)
        still_contactable = create(:purchase, :from_seller, seller: @seller)
        leave_audience(opted_out, can_contact: false)

        post = create(:seller_post, :published, seller: @seller)
        blast = create(:blast, :just_requested, post:)
        pending_key = RedisKey.blast_pending_recipients(blast.id)
        skipped_key = RedisKey.blast_skipped_emails(blast.id)
        allow_any_instance_of(described_class).to receive(:recipients_slice_size).and_return(1)
        allow_any_instance_of(described_class).to receive(:load_audience_members).and_wrap_original do |method|
          method.call.sort_by { _1.email == opted_out.email ? 0 : 1 }
        end
        allow(PostSendgridApi).to receive(:process).and_raise(StandardError, "provider down")

        expect { described_class.new.perform(blast.id) }.to raise_error(StandardError, "provider down")
        expect($redis.smembers(skipped_key)).to eq([opted_out.email])
        expect($redis.get(pending_key).to_i).to eq(1)

        allow(PostSendgridApi).to receive(:process).and_call_original
        allow_any_instance_of(described_class).to receive(:mark_blast_as_completed)

        described_class.new.perform(blast.id)

        expect(PostSendgridApi.mails.keys).to eq([still_contactable.email])
        expect($redis.get(pending_key).to_i).to eq(0)
        expect(described_class.fully_delivered?(blast.reload)).to eq(true)
      ensure
        $redis.del(pending_key, skipped_key) if pending_key
      end
    end

    describe "Attachments and UrlRedirect" do
      before do
        @followers = create_list(:active_follower, 2, user: @seller)
        @purchases = []
        @purchases << create(:purchase, :from_seller, seller: @seller)
        @purchases << create(:membership_purchase, :from_seller, seller: @seller)
        @post = create(:audience_post, :published, seller: @seller)
        @blast = create(:blast, :just_requested, post: @post)
      end

      it "creates the UrlRedirect records and adds a download button to the email" do
        @post.product_files << create(:product_file, link: nil, installment: @post)

        expect do
          described_class.new.perform(@blast.id)
        end.to change { UrlRedirect.count }.by(3)

        expect_sent_count 4

        url_redirect_for_followers = UrlRedirect.find_by!(installment_id: @post.id, purchase_id: nil)
        @followers.each do |follower|
          expect_sent_email follower.email, content_match: [
            /#{url_redirect_for_followers.download_page_url}.*View content/,
          ]
        end

        @purchases.each do |purchase|
          expect_sent_email purchase.email, content_match: [
            /#{UrlRedirect.find_by!(installment_id: @post.id, purchase_id: purchase.id, subscription_id: purchase.subscription_id).download_page_url}.*View content/,
          ]
        end
      end

      it "does not create the UrlRedirect records if the post has no attachments" do
        expect do
          described_class.new.perform(@blast.id)
        end.not_to change { UrlRedirect.count }

        expect_sent_count 4
        PostSendgridApi.mails.each do |email, _|
          expect_sent_email email, content_not_match: [
            /View content/,
          ]
        end
      end
    end

    context "recipients slice size" do
      before do
        stub_const("PostSendgridApi::MAX_RECIPIENTS", 10)
        @blast = create(:blast, :just_requested, post: basic_post_with_audience)
        create_list(:active_follower, 10, user: @seller) # there are now 11 followers
        @expected_base_args = { post: @blast.post, blast: @blast, cache: anything, on_withheld: anything }
      end

      it "is equal to PostSendgridApi::MAX_RECIPIENTS by default" do
        expect(PostSendgridApi).to receive(:process).with(recipients: satisfy { _1.size == 10 }, **@expected_base_args).once.and_call_original
        expect(PostSendgridApi).to receive(:process).with(recipients: satisfy { _1.size == 1 }, **@expected_base_args).once.and_call_original

        described_class.new.perform(@blast.id)

        expect_sent_count 11
      end

      it "can be controlled by redis key" do
        $redis.set(RedisKey.blast_recipients_slice_size, 4)

        expect(PostSendgridApi).to receive(:process).with(recipients: satisfy { _1.size == 4 }, **@expected_base_args).twice.and_call_original
        expect(PostSendgridApi).to receive(:process).with(recipients: satisfy { _1.size == 3 }, **@expected_base_args).once.and_call_original

        described_class.new.perform(@blast.id)

        expect_sent_count 11
      end
    end
  end

  describe "a staged Relaunch send" do
    let(:post) { create(:follower_post, :published, seller: @seller, relaunch_send: true) }
    let(:blast) { create(:blast, :just_requested, post:) }
    let!(:followers) { create_list(:active_follower, 20, user: @seller) }

    def perform = described_class.new.perform(blast.id)
    def resend_emails = PostResendApi.mails.keys
    def wave_size = RelaunchBlastGate.first_wave_size(followers.size)

    before do
      PostResendApi.mails.clear
      stub_const("RelaunchBlastGate::MIN_STAGED_AUDIENCE", 10)
    end

    it "sends the first wave and holds the rest for the gate" do
      perform

      expect(resend_emails.size).to eq(wave_size)
      expect(RelaunchBlastGate.awaiting_gate?(blast.reload)).to eq(true)
      expect(blast.completed_at).to be_nil
      expect(blast.delivery_status).to eq("awaiting_release")
    end

    it "books the gate before the wave is handed to the provider" do
      allow(PostResendApi).to receive(:process).and_wrap_original do |method, **args|
        expect(RelaunchBlastGate.awaiting_gate?(blast.reload)).to eq(true)
        expect(PostResendApi.mails.size).to be < wave_size
        method.call(**args)
      end

      perform
    end

    it "keeps the blast open after the wave instead of completing it" do
      perform
      perform

      expect(blast.reload.completed_at).to be_nil
      expect(resend_emails.size).to eq(wave_size)
    end

    it "sends the whole list once the gate released the remainder" do
      perform
      RelaunchBlastGate.release!(blast)
      perform

      expect(resend_emails.size).to eq(followers.size)
      expect(blast.reload.completed_at).to be_present
    end

    it "sends everything at once, with no gate, when the audience is too small to stage" do
      stub_const("RelaunchBlastGate::MIN_STAGED_AUDIENCE", 100)

      perform

      expect(resend_emails.size).to eq(followers.size)
      expect(RelaunchBlastGate.awaiting_gate?(blast.reload)).to eq(false)
      expect(blast.completed_at).to be_present
    end

    it "leaves an ordinary post on the existing sender" do
      post.update!(relaunch_send: false)
      perform

      expect(PostResendApi.mails).to be_empty
      expect(PostSendgridApi.mails.size).to eq(followers.size)
    end

    it "writes no gate state when the daily quota defers the send" do
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(1.hour.from_now)

      perform

      expect(resend_emails).to be_empty
      expect(RelaunchBlastGate.state(blast.reload)).to be_nil
      expect(RelaunchBlastGateJob).not_to have_enqueued_sidekiq_job(blast.id)
      expect(blast.delivery_status).not_to eq("awaiting_release")
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id))
    end

    it "stages the wave once the deferred send is admitted" do
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(1.hour.from_now)
      perform

      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(true)
      perform

      expect(resend_emails.size).to eq(wave_size)
      expect(RelaunchBlastGate.awaiting_gate?(blast.reload)).to eq(true)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id))
    end
  end

  describe "resending to non-openers" do
    let(:product) { create(:product, user: @seller, name: "Product one") }
    let(:post) { create(:product_post, :published, seller: @seller, link: product, bought_products: [product.unique_permalink]) }
    let!(:opened_sale) { create(:purchase, link: product, seller: @seller) }
    let!(:delivered_sale) { create(:purchase, link: product, seller: @seller) }
    let!(:sent_sale) { create(:purchase, link: product, seller: @seller) }

    before do
      # Simulate the original blast: every recipient was emailed (recorded in sent_post_emails and
      # email_infos), one of them opened it.
      [opened_sale, delivered_sale, sent_sale].each do |sale|
        SentPostEmail.create!(post:, email: sale.email)
      end
      create(:creator_contacting_customers_email_info_opened, installment: post, purchase: opened_sale)
      create(:creator_contacting_customers_email_info_delivered, installment: post, purchase: delivered_sale)
      create(:creator_contacting_customers_email_info_sent, installment: post, purchase: sent_sale)
    end

    it "sends only to original recipients who have not opened the email" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")
      described_class.new.perform(blast.id)

      expect_sent_count 2
      expect(PostSendgridApi.mails[delivered_sale.email]).to be_present
      expect(PostSendgridApi.mails[sent_sale.email]).to be_present
      expect(PostSendgridApi.mails[opened_sale.email]).to be_blank
      expect(blast.reload.completed_at).to be_present
    end

    it "bypasses the already-emailed guard so it can re-send to people in sent_post_emails" do
      expect(SentPostEmail.where(post:).count).to eq(3)

      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")
      described_class.new.perform(blast.id)

      # All recipients were already in sent_post_emails, yet the resend still goes out to non-openers.
      expect_sent_count 2
      # The resend does not add new sent_post_emails records.
      expect(SentPostEmail.where(post:).count).to eq(3)
    end

    it "sends nothing when everyone who was emailed has already opened" do
      create(:creator_contacting_customers_email_info_opened, installment: post, purchase: delivered_sale)
      create(:creator_contacting_customers_email_info_opened, installment: post, purchase: sent_sale)

      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")
      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload.completed_at).to be_present
    end

    it "does not delete sent_post_emails when a resend raises an error" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")
      allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(StandardError, "API failure")

      expect(SentPostEmail.where(post:).count).to eq(3)
    end

    it "refuses to rebuild a partially delivered resend once its sent set is gone" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")
      # An earlier attempt delivered some of the resend; with both the snapshot and the
      # per-blast sent set gone, nothing says who those were.
      blast.update!(started_at: Time.current, first_email_delivered_at: Time.current)

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(RuntimeError, /sent set for non-opener resend #{blast.id}/)

      expect_sent_count 0
      expect(blast.reload.completed_at).to be_nil
    end

    it "rebuilds a partially delivered resend while its sent set survives, skipping who already got it" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")
      blast.update!(started_at: Time.current, first_email_delivered_at: Time.current)
      $redis.sadd(RedisKey.blast_sent_emails(blast.id), delivered_sale.email)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(PostSendgridApi.mails[sent_sale.email]).to be_present
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(RedisKey.blast_sent_emails(blast.id)) if blast
    end

    it "keeps the per-blast sent set for the stalled-blast scan window" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")

      described_class.new.perform(blast.id)

      expect_sent_count 2
      expect($redis.ttl(RedisKey.blast_sent_emails(blast.id))).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
    ensure
      $redis.del(RedisKey.blast_sent_emails(blast.id)) if blast
    end

    it "resolves the unopened-recipient emails under the raised statement execution cap" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")

      # Once for the audience load, once for the unopened-recipient email resolution.
      expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 1.hour.to_i).twice.and_call_original
      described_class.new.perform(blast.id)

      expect_sent_count 2
      expect(blast.reload.completed_at).to be_present
    end

    describe "resend checkpoint" do
      let(:blast) { create(:blast, :just_requested, post:, recipient_filter: "unopened") }
      let(:checkpoint_key) { RedisKey.blast_resend_emails(blast.id) }

      after { $redis.del(checkpoint_key, "#{checkpoint_key}:tmp") }

      it "checkpoints the resolved non-opener emails while the blast is running and clears them on completion" do
        checkpoint_during_run = nil
        allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
        allow(PostSendgridApi).to receive(:process) do |**_kwargs|
          checkpoint_during_run = $redis.smembers(checkpoint_key)
        end

        described_class.new.perform(blast.id)

        expect(checkpoint_during_run).to match_array([delivered_sale.email, sent_sale.email])
        expect($redis.exists?(checkpoint_key)).to eq(false)
        expect(blast.reload.completed_at).to be_present
      end

      it "reuses the checkpoint on a later attempt instead of recomputing it" do
        $redis.sadd(checkpoint_key, [delivered_sale.email])

        expect_any_instance_of(Installment).not_to receive(:unopened_recipient_emails)
        described_class.new.perform(blast.id)

        expect_sent_count 1
        expect(PostSendgridApi.mails[delivered_sale.email]).to be_present
        expect(PostSendgridApi.mails[sent_sale.email]).to be_blank
      end

      it "renews a reused checkpoint when the resumed send fails" do
        $redis.sadd(checkpoint_key, [delivered_sale.email])
        $redis.expire(checkpoint_key, 5.minutes.to_i)
        allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
        expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

        expect do
          described_class.new.perform(blast.id)
        end.to raise_error(StandardError, "API failure")

        expect($redis.ttl(checkpoint_key)).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
      end

      it "keeps the checkpoint when the send fails so the next attempt can reuse it" do
        allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
        expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

        expect do
          described_class.new.perform(blast.id)
        end.to raise_error(StandardError, "API failure")

        expect($redis.smembers(checkpoint_key)).to match_array([delivered_sale.email, sent_sale.email])
      end

      it "ignores a partially written checkpoint left behind by a killed attempt" do
        # A half-finished write lives only at the :tmp key. The real key must stay absent
        # so the next attempt recomputes rather than sending to a fraction of the
        # non-openers.
        $redis.sadd("#{checkpoint_key}:tmp", ["stale@example.com"])

        described_class.new.perform(blast.id)

        expect_sent_count 2
        expect($redis.exists?("#{checkpoint_key}:tmp")).to eq(false)
      end
    end
  end

  describe "resending an Everyone post to non-openers" do
    let(:product) { create(:product, user: @seller) }
    let(:post) { create(:audience_post, :published, seller: @seller) }
    let!(:opened_sale) { create(:purchase, link: product, seller: @seller) }
    let!(:unopened_sale) { create(:purchase, link: product, seller: @seller) }
    let!(:opened_follower) { create(:active_follower, user: @seller) }
    let!(:unopened_follower) { create(:active_follower, user: @seller) }
    let!(:unsubscribed_follower) { create(:active_follower, user: @seller) }
    let!(:joined_later_follower) { create(:active_follower, user: @seller) }

    before do
      # The original send reached everyone but the follower who joined afterwards.
      [opened_sale, unopened_sale, opened_follower, unopened_follower, unsubscribed_follower].each do |recipient|
        create(:sent_post_email, post:, email: recipient.email)
      end
      unsubscribed_follower.mark_deleted!
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids).with(post.id, deadline: nil)
        .and_return({ purchase_ids: [opened_sale.id], follower_ids: [opened_follower.id], affiliate_ids: [] })
    end

    it "reaches the buyers and followers the original send reached who have not opened, and nobody else" do
      blast = create(:blast, :just_requested, post:, recipient_filter: "unopened")

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails.keys).to contain_exactly(unopened_sale.email, unopened_follower.email)
      expect(blast.reload.completed_at).to be_present
      expect(SentPostEmail.where(post:).count).to eq(5)
    end
  end

  describe "the last-day note to openers who did not click" do
    let(:product) { create(:product, user: @seller) }
    let(:post) { create(:audience_post, :published, seller: @seller) }
    let!(:clicker_sale) { create(:purchase, link: product, seller: @seller) }
    let!(:opener_sale) { create(:purchase, link: product, seller: @seller) }
    let!(:unopened_sale) { create(:purchase, link: product, seller: @seller) }

    before do
      [clicker_sale, opener_sale, unopened_sale].each { create(:sent_post_email, post:, email: _1.email) }
      # Only the opener who never clicked is the last-day note's audience: the clicker acted, and
      # the person who never opened the email has already had the non-opener resend.
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_ids_without_click).with(post.id, deadline: nil)
        .and_return({ purchase_ids: [opener_sale.id], follower_ids: [], affiliate_ids: [] })
    end

    it "re-sends the seller's own email to the openers who did not click, and nobody else" do
      blast = create(:blast, :just_requested, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails.keys).to contain_exactly(opener_sale.email)
      expect(blast.reload.completed_at).to be_present
    end

    it "leaves the buyer who clicked out of it" do
      expect(EmailEngagementDynamoStore).not_to receive(:opened_recipient_ids)

      blast = create(:blast, :just_requested, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)
      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails[clicker_sale.email]).to be_blank
      expect(PostSendgridApi.mails[unopened_sale.email]).to be_blank
    end

    it "does not withhold the delivery count, which is the original send's own audience" do
      post.update!(not_purchased_since: 1.year.ago)
      blast = create(:blast, :just_requested, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_OPENED_NO_CLICK)

      expect { described_class.new.perform(blast.id) }.not_to change { post.reload.delivery_counts_withheld? }.from(false)
      expect(blast.reload.completed_at).to be_present
    end
  end

  describe "audience load statement timeout" do
    it "loads the audience with a raised statement execution cap of one hour by default" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)

      expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 1.hour.to_i).and_call_original
      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload.completed_at).to be_present
    end

    it "honors the Redis override for the statement execution cap" do
      $redis.set(RedisKey.audience_member_load_max_execution_time_seconds, 2.hours.to_i)
      blast = create(:blast, :just_requested, post: basic_post_with_audience)

      expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 2.hours.to_i).and_call_original
      described_class.new.perform(blast.id)

      expect_sent_count 1
    ensure
      $redis.del(RedisKey.audience_member_load_max_execution_time_seconds)
    end
  end

  describe "audience snapshot for retry resume" do
    it "snapshots the audience member ids in Redis and clears the snapshot on completion" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)

      snapshot_during_run = nil
      allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      allow(PostSendgridApi).to receive(:process) do |**_kwargs|
        snapshot_during_run = $redis.lrange(snapshot_key, 0, -1)
      end

      described_class.new.perform(blast.id)

      expected_ids = AudienceMember.where(seller_id: post.seller_id).pluck(:id)
      expect(snapshot_during_run.map(&:to_i)).to match_array(expected_ids)
      expect($redis.exists?(snapshot_key)).to eq(false)
      expect(blast.reload.completed_at).to be_present
    end

    it "rebuilds the audience as it stood at started_at when a late resume finds no snapshot" do
      post = create(:audience_post, :published, seller: @seller)
      original_follower = create(:active_follower, user: @seller, created_at: 13.days.ago)
      AudienceMember.find_by!(seller_id: post.seller_id, email: original_follower.email).update_column(:created_at, 13.days.ago)
      blast = create(:blast, :just_requested, post:)
      # Twelve days in, well past any snapshot TTL, with recipients still owed from the
      # first attempt — the shape of gumroad-private#2520.
      blast.update!(started_at: 12.days.ago)
      $redis.set(RedisKey.blast_pending_recipients(blast.id), 1)
      later_joiner = create(:active_follower, user: @seller)

      expect(AudienceMember).to receive(:filter).with(hash_including(as_of: blast.started_at)).and_call_original

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect_sent_email(original_follower.email)
      expect(PostSendgridApi.mails).not_to have_key(later_joiner.email)
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
    end

    it "refuses a late rebuild when the filter reads state no timestamp can rewind" do
      post = basic_post_with_audience
      described_class::UNREBUILDABLE_FILTER_KEYS.each do |key|
        allow_any_instance_of(Installment).to receive(:audience_members_filter_params).and_return({ key => [1] })
        blast = create(:blast, :just_requested, post:)
        blast.update!(started_at: Time.current, first_email_delivered_at: Time.current)

        expect do
          described_class.new.perform(blast.id)
        end.to raise_error(RuntimeError, /filter's eligibility cannot be rebuilt/)

        expect(blast.reload.completed_at).to be_nil
      end

      expect_sent_count 0
    end

    it "refuses a late rebuild of a has-opened email, whose openers are read as they are today" do
      opened_post = create(:seller_post, :published, seller: @seller)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return([create(:purchase, link: create(:product, user: @seller)).id])
      post = create(:seller_post, :published, seller: @seller, opened_post_id: opened_post.external_id)
      blast = create(:blast, :just_requested, post:)
      blast.update!(started_at: Time.current, first_email_delivered_at: Time.current)

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(RuntimeError, /filter's eligibility cannot be rebuilt/)
      expect_sent_count 0
    end

    it "treats a resume past the grace window as stale even before the first delivery" do
      post = basic_post_with_audience
      allow_any_instance_of(Installment).to receive(:audience_members_filter_params).and_return({ minimum_license_uses: 1 })
      blast = create(:blast, :just_requested, post:)
      blast.update!(started_at: 2.days.ago)

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(RuntimeError, /filter's eligibility cannot be rebuilt/)

      expect_sent_count 0
    end

    it "lets a first-run crash inside the grace window rebuild even for an unrebuildable filter" do
      post = basic_post_with_audience
      allow_any_instance_of(Installment).to receive(:audience_members_filter_params).and_return({ minimum_license_uses: 1 })
      blast = create(:blast, :just_requested, post:)
      blast.update!(started_at: 1.hour.ago)

      described_class.new.perform(blast.id)

      expect(blast.reload.completed_at).to be_present
    end

    it "completes without a live rebuild when a resume with no snapshot owes no more recipients" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      blast.update!(started_at: 1.hour.ago)
      pending_key = RedisKey.blast_pending_recipients(blast.id)
      # Everything was already handed to the ESP; this resume exists only to stamp
      # `completed_at`, so a missing snapshot must neither stall it nor pull in the
      # follower who joined after the original send.
      $redis.set(pending_key, 0)
      create(:active_follower, user: @seller)

      unrestricted = false
      allow(AudienceMember).to receive(:filter).and_wrap_original do |original, **kwargs|
        unrestricted = true unless kwargs.key?(:ids)
        original.call(**kwargs)
      end

      described_class.new.perform(blast.id)

      expect(unrestricted).to eq(false)
      expect_sent_count 0
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(pending_key) if pending_key
    end

    it "resumes from the snapshot on retry using only an id-restricted filter" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      snapshotted_ids = AudienceMember.where(seller_id: post.seller_id).pluck(:id)
      $redis.rpush(snapshot_key, snapshotted_ids)

      # The retry must never run the unrestricted filter (that's the expensive query the
      # snapshot exists to avoid) — every call must be bounded to the snapshotted ids.
      expect(AudienceMember).to receive(:filter).with(hash_including(ids: snapshotted_ids)).and_call_original
      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload.completed_at).to be_present
      expect($redis.exists?(snapshot_key)).to eq(false)
    ensure
      $redis.del(snapshot_key)
    end

    it "renews a reused audience snapshot when the resumed send fails" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      $redis.rpush(snapshot_key, AudienceMember.where(seller_id: post.seller_id).pluck(:id))
      $redis.expire(snapshot_key, 5.minutes.to_i)
      allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(StandardError, "API failure")

      expect($redis.ttl(snapshot_key)).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
      expect($redis.ttl(RedisKey.blast_pending_recipients(blast.id))).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
    ensure
      $redis.del(snapshot_key, RedisKey.blast_pending_recipients(blast.id)) if snapshot_key
    end

    it "revalidates the snapshot under the raised statement execution cap" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      $redis.rpush(snapshot_key, AudienceMember.where(seller_id: post.seller_id).pluck(:id))

      # The id-restricted revalidation still joins large tables per slice and can exceed
      # the database's default statement cap on huge audiences — the retry path must use
      # the same raised cap as the fresh audience load.
      expect(WithMaxExecutionTime).to receive(:timeout_queries).with(seconds: 1.hour.to_i).and_call_original
      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(snapshot_key)
    end

    it "revalidates the snapshot in slices small enough to stay on the primary key" do
      post = basic_post_with_audience
      create(:active_follower, user: @seller)
      create(:active_follower, user: @seller)
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      snapshotted_ids = AudienceMember.where(seller_id: post.seller_id).pluck(:id)
      expect(snapshotted_ids.size).to be >= 3
      $redis.rpush(snapshot_key, snapshotted_ids)

      # A big `IN (...)` list makes MySQL abandon the primary key and scan the whole
      # table, so the revalidation must never hand the filter more ids than the slice
      # size — regardless of how large the audience is.
      stub_const("#{described_class}::REVALIDATION_SLICE_SIZE", 2)
      slice_sizes = []
      allow(AudienceMember).to receive(:filter).and_wrap_original do |original, **kwargs|
        slice_sizes << kwargs[:ids].size
        original.call(**kwargs)
      end

      described_class.new.perform(blast.id)

      expect(slice_sizes.size).to eq((snapshotted_ids.size / 2.0).ceil)
      expect(slice_sizes).to all(be <= 2)
      expect(slice_sizes.sum).to eq(snapshotted_ids.size)
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(snapshot_key)
    end

    it "drops snapshotted members who have since left the audience" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      snapshotted_ids = AudienceMember.where(seller_id: post.seller_id).pluck(:id)
      departed_id = snapshotted_ids.max + 1_000
      $redis.rpush(snapshot_key, snapshotted_ids + [departed_id])

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(snapshot_key)
    end

    it "drops snapshotted members who lost the targeted role but kept their audience row" do
      # A follower who is ALSO a customer keeps their audience_members row when they
      # unsubscribe from follower updates — only the follower entry leaves the row's
      # details. A follower-targeted retry must not email them from the stale snapshot.
      post = create(:follower_post, :published, seller: @seller)
      follower = create(:active_follower, user: @seller)
      # Give the follower a purchase too, so their audience_members row SURVIVES the
      # follower opt-out below — the mixed-role case this test is about.
      create(:free_purchase, link: create(:product, user: @seller), seller: @seller, email: follower.email)
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      snapshotted_ids = AudienceMember.filter(seller_id: post.seller_id, params: post.audience_members_filter_params).pluck(:id)
      expect(snapshotted_ids).not_to be_empty
      $redis.rpush(snapshot_key, snapshotted_ids)

      # Simulate the mixed-role opt-out between attempts: unsubscribing removes the
      # follower entry from the member's details, but the row survives because they're
      # still a customer.
      follower.mark_deleted!
      expect(AudienceMember.find_by(email: follower.email, seller: @seller)).to be_present

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails[follower.email]).to be_blank
      expect_sent_count 0
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(snapshot_key)
    end

    it "drops snapshotted members whose qualifying purchase left the audience even though their row survives" do
      # A buyer who is ALSO a follower: refunding the purchase removes it from the
      # member's details but keeps the audience_members row (they're still a follower).
      # A retried product blast must not email them from the stale snapshot.
      product = create(:product, user: @seller)
      purchase = create(:free_purchase, link: product, seller: @seller)
      create(:active_follower, user: @seller, email: purchase.email)
      post = create(:product_post, :published, seller: @seller, link: product, bought_products: [product.unique_permalink])
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      snapshotted_ids = AudienceMember.filter(seller_id: post.seller_id, params: post.audience_members_filter_params).pluck(:id)
      expect(snapshotted_ids).not_to be_empty
      $redis.rpush(snapshot_key, snapshotted_ids)

      # Simulate the purchase leaving the audience (refund) between snapshot and retry.
      purchase.update_columns(stripe_refunded: true)
      purchase.rebuild_audience_member_details
      expect(AudienceMember.find_by(email: purchase.email, seller: @seller)).to be_present

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails[purchase.email]).to be_blank
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(snapshot_key) if snapshot_key
    end

    it "ignores a leftover partial write at the temporary key and re-runs the filter" do
      # If a worker dies partway through writing the snapshot, the half-written list
      # lives only at the :tmp key — the real key must stay absent so a retry re-runs
      # the full audience filter instead of sending to a fraction of the audience.
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)
      $redis.rpush("#{snapshot_key}:tmp", 1)

      expect(AudienceMember).to receive(:filter).and_call_original
      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect($redis.exists?("#{snapshot_key}:tmp")).to eq(false)
      expect(blast.reload.completed_at).to be_present
    ensure
      $redis.del(snapshot_key, "#{snapshot_key}:tmp")
    end

    it "keeps the snapshot when the send fails so the retry can reuse it" do
      post = basic_post_with_audience
      blast = create(:blast, :just_requested, post:)
      snapshot_key = RedisKey.blast_audience_snapshot(blast.id)

      allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))
      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(StandardError, "API failure")

      expect($redis.exists?(snapshot_key)).to eq(true)
    ensure
      $redis.del(snapshot_key)
    end

    it "keeps earlier provider sends when a later provider fails" do
      post = basic_post_with_audience
      first_follower = post.seller.followers.first
      second_follower = create(:active_follower, user: @seller)
      blast = create(:blast, :just_requested, post:)

      # `group_by` preserves first-seen order, so routing the first address the job asks
      # about to Resend is what puts the succeeding provider ahead of the failing one.
      # Keying on a fixed address instead would depend on the audience query's ordering.
      resend_email = nil
      allow(PostEmailApi).to receive(:provider_for) do |email:, **|
        resend_email ||= email
        email == resend_email ? MailerInfo::EMAIL_PROVIDER_RESEND : MailerInfo::EMAIL_PROVIDER_SENDGRID
      end
      allow(PostResendApi).to receive(:process)
      expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(StandardError, "API failure")

      emails = [first_follower.email, second_follower.email]
      failed_email = (emails - [resend_email]).sole
      # The provider that already accepted its slice has its rows; the slice that raised
      # never wrote any, so a retry re-sends exactly it.
      expect(SentPostEmail.where(post:, email: resend_email).count).to eq(1)
      expect(SentPostEmail.where(post:, email: failed_email).count).to eq(0)
      expect(blast.reload.completed_at).to be_blank
    end
  end

  describe "error handling" do
    it "leaves no sent_post_emails records if a provider send raises an error" do
      # Setup post and blast
      post = create(:audience_post, :published, seller: @seller)
      create(:active_follower, user: @seller)
      blast = create(:blast, :just_requested, post: post)

      # Mock the provider send to raise an error
      allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      expect(PostSendgridApi).to receive(:process).and_raise(StandardError.new("API failure"))

      # Run the job and expect it to raise the error
      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(StandardError, "API failure")

      # Rows are written only after the provider accepts, so a failed slice leaves none behind.
      expect(SentPostEmail.where(post: post).count).to eq(0)
    end
  end

  describe ".fully_delivered?" do
    let(:blast) { create(:blast, post: basic_post_with_audience, completed_at: nil) }
    let(:pending_key) { RedisKey.blast_pending_recipients(blast.id) }

    it "is false when the sender never published an owed count" do
      expect(described_class.fully_delivered?(blast)).to be(false)
    end

    it "is false while recipients are still owed" do
      $redis.set(pending_key, 5)

      expect(described_class.fully_delivered?(blast)).to be(false)
    end

    it "is true once every recipient has been handed over" do
      $redis.set(pending_key, 0)

      expect(described_class.fully_delivered?(blast)).to be(true)
    end

    it "is true when the count went negative through a re-delivered slice" do
      $redis.set(pending_key, -2)

      expect(described_class.fully_delivered?(blast)).to be(true)
    end

    it "is false once completed_at is already set" do
      $redis.set(pending_key, 0)
      blast.update!(completed_at: Time.current)

      expect(described_class.fully_delivered?(blast)).to be(false)
    end

    it "is false for a non-opener resend that still owes recipients" do
      blast.update!(recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
      $redis.set(pending_key, 1)

      expect(described_class.fully_delivered?(blast)).to be(false)

      $redis.set(pending_key, 0)
      expect(described_class.fully_delivered?(blast)).to be(true)
    end
  end

  describe "members without an email" do
    # The provider raises on a blank recipient email, and every retry re-reads the same audience
    # and dies on the same slice, so one such row strands the whole blast (gumroad-private#2338).
    def blank_out_audience_email(email)
      AudienceMember.find_by!(seller: @seller, email:).update_column(:email, "")
    end

    it "delivers to the rest of the audience instead of raising" do
      post = create(:audience_post, :published, seller: @seller)
      create(:active_follower, user: @seller, email: "reachable@example.com")
      create(:active_follower, user: @seller, email: "blank@example.com")
      blank_out_audience_email("blank@example.com")
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect_sent_email "reachable@example.com"
      expect(blast.reload.completed_at).to be_present
    end

    it "completes a blast whose entire audience has no email" do
      post = create(:audience_post, :published, seller: @seller)
      create(:active_follower, user: @seller, email: "blank@example.com")
      blank_out_audience_email("blank@example.com")
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      expect_sent_count 0
      expect(blast.reload.completed_at).to be_present
    end

    it "drops them on a non-opener resend too" do
      post = create(:audience_post, :published, seller: @seller)
      create(:active_follower, user: @seller, email: "reachable@example.com")
      create(:active_follower, user: @seller, email: "blank@example.com")
      blank_out_audience_email("blank@example.com")
      blast = create(:blast, :just_requested, post:, recipient_filter: PostEmailBlast::RECIPIENT_FILTER_UNOPENED)
      allow_any_instance_of(Installment).to receive(:unopened_recipient_emails).and_return(["reachable@example.com", ""])

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect_sent_email "reachable@example.com"
    end
  end

  describe "one large blast per seller per day" do
    it "holds a second large blast until the quota's overnight window" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at)

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails).to be_empty
      expect(described_class).to have_enqueued_sidekiq_job(blast.id).at(run_at)
      expect(blast.reload.completed_at).to be_nil
      expect($redis.get(RedisKey.blast_quota_deferred_until(blast.id))).to eq(run_at.iso8601)
      expect($redis.ttl(RedisKey.blast_quota_deferred_until(blast.id))).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "schedules one deferred copy per blast while the recorded deferral is still ahead" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at)

      described_class.new.perform(blast.id)
      described_class.new.perform(blast.id)

      expect(described_class.jobs.count { _1["args"] == [blast.id] }).to eq(1)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "schedules again once the recorded deferral has passed" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.minute.ago.iso8601)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at)

      described_class.new.perform(blast.id)

      expect(described_class).to have_enqueued_sidekiq_job(blast.id).at(run_at)
      expect($redis.get(RedisKey.blast_quota_deferred_until(blast.id))).to eq(run_at.iso8601)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "ends a blast with a visible reason when the next slot is past its content window" do
      blast = create(:blast, :just_requested, requested_at: 3.days.ago, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.hour.ago.iso8601)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails).to be_empty
      expect(described_class.jobs.count { _1["args"] == [blast.id] }).to eq(0)
      expect(blast.reload).to have_attributes(completed_at: nil, delivery_count: 0)
      expect(blast.expired_at).to be_within(5.seconds).of(Time.current)
      expect(blast.expiry_reason).to eq(PostEmailBlast::EXPIRY_QUOTA)
      expect(blast.delivery_status).to eq("expired")
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "gives back a slot the blast claimed but never recorded as admitted when it expires" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      slot_key = RedisKey.seller_large_blast_quota(blast.seller_id, Date.current)
      $redis.set(slot_key, "post_blast:#{blast.id}", ex: 1.hour.to_i)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.minute.ago.iso8601)

      described_class.new.perform(blast.id)

      expect(blast.reload.delivery_status).to eq("expired")
      expect($redis.exists?(slot_key)).to eq(false)
    ensure
      $redis.del(slot_key, RedisKey.blast_quota_deferred_until(blast.id), RedisKey.blast_quota_admitted(blast.id)) if blast
    end

    it "does not send an expired blast when a stray job runs for it" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      blast.update!(expired_at: 1.hour.ago)
      expect(SellerLargeBlastQuota).not_to receive(:allow?)

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails).to be_empty
      expect(blast.reload.completed_at).to be_nil
    end

    it "still defers a blast whose next slot is inside its content window" do
      # The overnight slot is up to 29h away, so the blast has to be requested recently
      # enough that the slot always lands inside its 2-day content window, whatever time
      # of day the suite runs. A day-old request falls outside it before 05:00 UTC.
      blast = create(:blast, :just_requested, requested_at: 6.hours.ago, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at)

      described_class.new.perform(blast.id)

      expect(described_class).to have_enqueued_sidekiq_job(blast.id).at(run_at)
      expect(blast.reload.expired_at).to be_nil
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "expires a blast that was never deferred when its first deferral would land past the content window" do
      blast = create(:blast, :just_requested, requested_at: 1.5.days.ago, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(Time.current + 1.day)

      described_class.new.perform(blast.id)

      expect(described_class.jobs.count { _1["args"] == [blast.id] }).to eq(0)
      expect(blast.reload.delivery_status).to eq("expired")
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "does not expire a blast that another copy already admitted" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_admitted(blast.id), Time.current.utc.iso8601)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(Time.current + 1.day)
      allow_any_instance_of(described_class).to receive(:admitted?).and_return(false)

      described_class.new.perform(blast.id)

      expect(blast.reload.expired_at).to be_nil
      expect($redis.exists?(RedisKey.blast_quota_admitted(blast.id))).to eq(true)
    ensure
      $redis.del(RedisKey.blast_quota_admitted(blast.id)) if blast
    end

    it "does not expire a blast whose first delivery landed during the expiry" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.minute.ago.iso8601)
      job = described_class.new
      job.instance_variable_set(:@blast, blast)
      PostEmailBlast.where(id: blast.id).update_all(first_email_delivered_at: Time.current)

      expect(job.send(:expire_past_content_window)).to eq(false)

      expect(blast.reload.expired_at).to be_nil
      expect($redis.exists?(RedisKey.blast_quota_admitted(blast.id))).to eq(false)
    ensure
      $redis.del(RedisKey.blast_quota_admitted(blast.id), RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "does not send a blast whose expiry another copy already decided" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_admitted(blast.id), "expired")
      expect(SellerLargeBlastQuota).not_to receive(:allow?)

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails).to be_empty
      expect(blast.reload.delivery_status).to eq("expired")
      expect(described_class.jobs.count { _1["args"] == [blast.id] }).to eq(0)
    ensure
      $redis.del(RedisKey.blast_quota_admitted(blast.id)) if blast
    end

    it "gives the daily slot back when a copy claims it but an expiry wins the race" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?) do
        $redis.set(RedisKey.blast_quota_admitted(blast.id), "expired")
        true
      end
      expect(SellerLargeBlastQuota).to receive(:release).with(seller_id: blast.post.seller_id, blast_id: blast.id, kind: "post_blast")

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails).to be_empty
    ensure
      $redis.del(RedisKey.blast_quota_admitted(blast.id)) if blast
    end

    it "does not re-defer a copy that lost the race to an expiry" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_admitted(blast.id), "expired")
      allow_any_instance_of(described_class).to receive(:admitted?).and_return(false)

      described_class.new.perform(blast.id)

      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
      expect(described_class.jobs.count { _1["args"] == [blast.id] }).to eq(0)
    ensure
      $redis.del(RedisKey.blast_quota_admitted(blast.id)) if blast
    end

    it "sends a blast that was admitted even when its stale deferral marker is still set" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_admitted(blast.id), Time.current.utc.iso8601)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.minute.ago.iso8601)
      expect(SellerLargeBlastQuota).not_to receive(:allow?)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload).to have_attributes(expired_at: nil)
      expect(blast.completed_at).to be_present
    ensure
      $redis.del(RedisKey.blast_quota_admitted(blast.id), RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "does not expire a blast that already delivered" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      blast.update!(first_email_delivered_at: 1.hour.ago)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(Time.current + 1.day)
      allow_any_instance_of(described_class).to receive(:admitted?).and_return(false)

      described_class.new.perform(blast.id)

      expect(blast.reload.expired_at).to be_nil
    end

    it "expires a deferred copy that runs after the content window even when its slot is free" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.minute.ago.iso8601)
      expect(SellerLargeBlastQuota).not_to receive(:allow?)

      described_class.new.perform(blast.id)

      expect(PostSendgridApi.mails).to be_empty
      expect(blast.reload.delivery_status).to eq("expired")
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    ensure
      $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
    end

    it "sends an old blast that was never quota-deferred" do
      blast = create(:blast, :just_requested, requested_at: 4.days.ago, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(true)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload).to have_attributes(expired_at: nil)
      expect(blast.completed_at).to be_present
    end

    it "clears the deferral marker when the blast is admitted" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      $redis.set(RedisKey.blast_quota_deferred_until(blast.id), 1.hour.from_now.iso8601)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(true)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    end

    it "does not consult the quota again for a blast that already delivered" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      blast.update!(first_email_delivered_at: 1.day.ago)
      expect(SellerLargeBlastQuota).not_to receive(:allow?)

      described_class.new.perform(blast.id)

      expect_sent_count 1
      expect(blast.reload.completed_at).to be_present
    end

    it "records admission when the quota grants it, so a resume before the first delivery stamp skips the quota" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      admitted_key = RedisKey.blast_quota_admitted(blast.id)
      expect(SellerLargeBlastQuota).to receive(:allow?).once.and_return(true)
      admitted_during_run = nil
      allow(PostEmailApi).to receive(:provider_for).and_return(MailerInfo::EMAIL_PROVIDER_SENDGRID)
      allow(PostSendgridApi).to receive(:process) { admitted_during_run = $redis.ttl(admitted_key) }

      described_class.new.perform(blast.id)

      expect(admitted_during_run).to be_between(13.days.to_i, AlertOnStalledPostEmailBlastsJob::LOOKBACK.to_i).inclusive
      expect($redis.exists?(admitted_key)).to eq(false)

      # Same blast, admission recorded, no delivery stamp yet: the quota is not consulted again.
      $redis.set(admitted_key, Time.current.utc.iso8601)
      blast.update!(completed_at: nil)
      described_class.new.perform(blast.id)
    ensure
      $redis.del(admitted_key) if admitted_key
    end

    it "releases the deferral marker when the requeue fails" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(described_class).to receive(:perform_at).and_return(nil)

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(RuntimeError, /did not requeue/)

      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    end

    it "releases the deferral marker when the requeue raises" do
      blast = create(:blast, :just_requested, post: basic_post_with_audience)
      allow(SellerLargeBlastQuota).to receive(:allow?).and_return(false)
      allow(described_class).to receive(:perform_at).and_raise(Redis::CannotConnectError)

      expect do
        described_class.new.perform(blast.id)
      end.to raise_error(Redis::CannotConnectError)

      expect($redis.exists?(RedisKey.blast_quota_deferred_until(blast.id))).to eq(false)
    end
  end

  describe "the daily large-blast slot goes to the earliest request" do
    let(:slot_key) { RedisKey.seller_large_blast_quota(@seller.id, Date.current) }

    before do
      # Two followers, so a threshold of 2 makes every blast of this seller "large".
      $redis.set(RedisKey.seller_large_blast_threshold, 2)
      create_list(:active_follower, 2, user: @seller)
    end

    after do
      $redis.del(RedisKey.seller_large_blast_threshold, slot_key)
    end

    def blast_for(requested_at:)
      create(:blast, :just_requested, post: create(:audience_post, :published, seller: @seller), requested_at:)
    end

    def clear_state(*blasts)
      blasts.each do |b|
        $redis.del(RedisKey.blast_quota_admitted(b.id), RedisKey.blast_quota_deferred_until(b.id), RedisKey.blast_audience_snapshot(b.id))
      end
    end

    it "does not let a later blast take the slot while the earlier one is still loading its audience" do
      earlier = blast_for(requested_at: 2.minutes.ago)
      later = blast_for(requested_at: Time.current)

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to be_nil
      expect($redis.exists?(RedisKey.blast_quota_admitted(later.id))).to eq(false)
      expect(later.reload.completed_at).to be_nil
      expect(described_class).to have_enqueued_sidekiq_job(later.id).at(SellerLargeBlastQuota::EARLIER_BLAST_RECHECK_DELAY.from_now)

      # The earlier one finishes loading and takes the slot.
      described_class.new.perform(earlier.id)

      expect($redis.get(slot_key)).to eq("post_blast:#{earlier.id}")
      expect(earlier.reload.completed_at).to be_present

      # The later one comes back, finds the slot spent and waits for the next day.
      $redis.del(RedisKey.blast_quota_deferred_until(later.id))
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at)
      described_class.new.perform(later.id)

      expect(later.reload.completed_at).to be_nil
      expect(described_class).to have_enqueued_sidekiq_job(later.id).at(run_at)
    ensure
      clear_state(earlier, later) if earlier && later
    end

    it "defers until the next day, not minutes, when the earlier blast is known to be large" do
      earlier = blast_for(requested_at: 2.minutes.ago)
      later = blast_for(requested_at: Time.current)
      $redis.rpush(RedisKey.blast_audience_snapshot(earlier.id), [1, 2])
      run_at = Time.zone.tomorrow.beginning_of_day + 5.hours
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(run_at)

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to be_nil
      expect(described_class).to have_enqueued_sidekiq_job(later.id).at(run_at)
    ensure
      clear_state(earlier, later) if earlier && later
    end

    it "lets the later blast send when the earlier one turned out small" do
      earlier = blast_for(requested_at: 2.minutes.ago)
      later = blast_for(requested_at: Time.current)
      $redis.rpush(RedisKey.blast_audience_snapshot(earlier.id), [1])

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to eq("post_blast:#{later.id}")
      expect(later.reload.completed_at).to be_present
    ensure
      clear_state(earlier, later) if earlier && later
    end

    it "ignores an earlier blast that already has a quota decision, is finished or expired, or was requested yesterday" do
      admitted = blast_for(requested_at: 4.minutes.ago)
      $redis.set(RedisKey.blast_quota_admitted(admitted.id), Time.current.utc.iso8601)
      completed = blast_for(requested_at: 3.minutes.ago)
      completed.update!(completed_at: Time.current)
      expired = blast_for(requested_at: 2.minutes.ago)
      expired.update!(expired_at: Time.current)
      yesterday = blast_for(requested_at: Time.current.beginning_of_day - 1.minute)
      later = blast_for(requested_at: Time.current)

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to eq("post_blast:#{later.id}")
      expect(later.reload.completed_at).to be_present
    ensure
      clear_state(*[admitted, completed, expired, yesterday, later].compact)
    end

    it "does not hold a later blast behind an earlier one that never finished loading, past the grace period" do
      stuck = blast_for(requested_at: SellerLargeBlastQuota::UNKNOWN_SIZE_GRACE.ago - 1.minute)
      later = blast_for(requested_at: Time.current)

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to eq("post_blast:#{later.id}")
    ensure
      clear_state(stuck, later) if stuck && later
    end

    it "does not hold back an earlier blast for a later one" do
      earlier = blast_for(requested_at: 2.minutes.ago)
      later = blast_for(requested_at: Time.current)
      $redis.rpush(RedisKey.blast_audience_snapshot(later.id), [1, 2])

      described_class.new.perform(earlier.id)

      expect($redis.get(slot_key)).to eq("post_blast:#{earlier.id}")
    ensure
      clear_state(earlier, later) if earlier && later
    end

    it "does not look at other sellers' blasts" do
      other_seller = create(:named_user)
      create(:blast, :just_requested, post: create(:audience_post, :published, seller: other_seller), requested_at: 2.minutes.ago)
      later = blast_for(requested_at: Time.current)

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to eq("post_blast:#{later.id}")
    ensure
      clear_state(later) if later
    end

    it "fails closed when Redis cannot be read while looking for earlier blasts" do
      blast_for(requested_at: 2.minutes.ago)
      later = blast_for(requested_at: Time.current)
      allow($redis).to receive(:exists?).and_call_original
      allow($redis).to receive(:exists?).with(RedisKey.blast_quota_admitted(PostEmailBlast.where.not(id: later.id).last.id)).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)
      allow(SellerLargeBlastQuota).to receive(:deferred_run_at).and_return(Time.zone.tomorrow.beginning_of_day + 5.hours)

      described_class.new.perform(later.id)

      expect($redis.get(slot_key)).to be_nil
      expect(later.reload.completed_at).to be_nil
    ensure
      clear_state(later) if later
    end
  end

  describe "splitting large blasts into slice jobs" do
    # Each example builds its own seller + audience so follower counts are exact and no
    # example's audience leaks into the next (the audience filter is all-of-the-seller's).
    def audience_post_with_followers(count)
      seller = create(:named_user)
      post = create(:audience_post, :published, seller:)
      create_list(:active_follower, count, user: seller)
      [post, seller]
    end

    it "enqueues one slice job per chunk and sends nothing inline" do
      post, = audience_post_with_followers(2_002)
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      jobs = SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }
      expect(jobs.size).to eq(2)
      expect(jobs.first[0]).to eq(blast.id)
      expect(jobs.first[1]).to match(/\A[0-9a-f]{64}\z/)
      expect(jobs.first[1]).to eq(jobs.last[1])
      expect($redis.get(RedisKey.blast_active_slice_partition(blast.id))).to eq(jobs.first[1])
      stored_chunks = $redis.lrange(RedisKey.blast_slice_partition_chunks(blast.id, jobs.first[1]), 0, -1).map { JSON.parse(_1) }
      expect(stored_chunks).to eq(jobs.map(&:last))
      expect(jobs.first[2, 2]).to eq([0, 2])
      expect(jobs.last[2, 2]).to eq([1, 2])
      # The chunks are disjoint and cover the whole filtered audience, in order.
      expect(jobs.first.last.size).to eq(2_000)
      expect(jobs.last.last.size).to eq(2)
      expect((jobs.first.last + jobs.last.last).uniq.size).to eq(2_002)
      expect(PostSendgridApi.mails).to be_empty
      # The parent only distributes; the last slice job stamps completion.
      expect(blast.reload.completed_at).to be_nil
      expect(blast.reload.started_at).to be_present
    end

    it "holds the partition mutation lock while publishing a replacement partition" do
      post, = audience_post_with_followers(2_002)
      blast = create(:blast, :just_requested, post:)
      lock_key = RedisKey.blast_slice_partition_mutation_lock(blast.id)
      lock_was_held = nil
      job = described_class.new
      allow(job).to receive(:write_slice_partition).and_wrap_original do |original, partition_key, chunks|
        lock_was_held = !$redis.set(lock_key, "intruder", nx: true, ex: 10)
        original.call(partition_key, chunks)
      end

      job.perform(blast.id)

      expect(lock_was_held).to be(true)
      expect(SendPostBlastEmailsSliceJob.jobs.size).to eq(2)
    ensure
      $redis.del(lock_key) if lock_key
    end

    it "publishes the full owed count for the slice jobs to decrement" do
      post, = audience_post_with_followers(2_002)
      blast = create(:blast, :just_requested, post:)
      pending_key = RedisKey.blast_pending_recipients(blast.id)

      described_class.new.perform(blast.id)

      expect($redis.get(pending_key).to_i).to eq(2_002)
    ensure
      $redis.del(pending_key)
    end

    it "reuses an active partition instead of repartitioning a parent retry" do
      post, = audience_post_with_followers(11)
      $redis.set(RedisKey.blast_child_split_threshold, 10)
      $redis.set(RedisKey.blast_child_slice_size, 6)
      blast = create(:blast, :just_requested, post:)
      pending_key = RedisKey.blast_pending_recipients(blast.id)

      described_class.new.perform(blast.id)
      first_jobs = SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }
      partition_key = first_jobs.first[1]
      $redis.set(pending_key, 7)
      SendPostBlastEmailsSliceJob.jobs.clear

      # The stored chunks already fix the recipients; the retry must not reload or
      # revalidate the audience just to discard it.
      expect(AudienceMember).not_to receive(:filter)
      described_class.new.perform(blast.id)

      expect(SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }).to eq(first_jobs)
      expect($redis.get(RedisKey.blast_active_slice_partition(blast.id))).to eq(partition_key)
      expect($redis.get(pending_key).to_i).to eq(7)
    ensure
      $redis.del(RedisKey.blast_child_split_threshold, RedisKey.blast_child_slice_size, pending_key)
    end

    it "repartitions from a fresh audience load when the active partition's chunk list has expired" do
      post, = audience_post_with_followers(11)
      $redis.set(RedisKey.blast_child_split_threshold, 10)
      $redis.set(RedisKey.blast_child_slice_size, 6)
      blast = create(:blast, :just_requested, post:)
      $redis.set(RedisKey.blast_active_slice_partition(blast.id), "expired-chunks-partition")

      described_class.new.perform(blast.id)

      jobs = SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }
      expect(jobs.size).to eq(2)
      expect(jobs.first[1]).not_to eq("expired-chunks-partition")
      expect($redis.get(RedisKey.blast_active_slice_partition(blast.id))).to eq(jobs.first[1])
    ensure
      $redis.del(RedisKey.blast_child_split_threshold, RedisKey.blast_child_slice_size)
    end

    it "reuses a partition another parent published while this parent loaded the audience" do
      post, seller = audience_post_with_followers(11)
      $redis.set(RedisKey.blast_child_split_threshold, 10)
      $redis.set(RedisKey.blast_child_slice_size, 6)
      blast = create(:blast, :just_requested, post:)
      existing_partition_key = "existing-partition"
      existing_chunks = AudienceMember.where(seller_id: seller).limit(2).pluck(:id).map { [_1] }
      installed_existing_partition = false
      allow(AudienceMember).to receive(:filter).and_wrap_original do |original, **kwargs|
        original.call(**kwargs).tap do
          unless installed_existing_partition
            $redis.rpush(RedisKey.blast_slice_partition_chunks(blast.id, existing_partition_key), existing_chunks.map(&:to_json))
            $redis.set(RedisKey.blast_active_slice_partition(blast.id), existing_partition_key)
            installed_existing_partition = true
          end
        end
      end

      described_class.new.perform(blast.id)

      jobs = SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }
      expect(jobs.map { _1[1] }).to eq([existing_partition_key, existing_partition_key])
      expect(jobs.map(&:last)).to eq(existing_chunks)
      expect($redis.get(RedisKey.blast_active_slice_partition(blast.id))).to eq(existing_partition_key)
    ensure
      $redis.del(RedisKey.blast_child_split_threshold, RedisKey.blast_child_slice_size,
                 RedisKey.blast_active_slice_partition(blast.id),
                 RedisKey.blast_slice_partition_chunks(blast.id, existing_partition_key)) if blast
    end

    it "checks already-emailed recipients in bounded IN-list batches" do
      stub_const("PostBlastSending::ALREADY_EMAILED_SLICE_SIZE", 2)
      post, = audience_post_with_followers(5)
      blast = create(:blast, :just_requested, post:)
      batch_sizes = []
      allow_any_instance_of(Installment).to receive(:sent_post_emails).and_wrap_original do |original|
        original.call.tap do |relation|
          allow(relation).to receive(:where).and_wrap_original do |where_original, *args, **kwargs|
            emails = kwargs[:email] || args.first&.[](:email)
            batch_sizes << Array(emails).size if emails
            where_original.call(*args, **kwargs)
          end
        end
      end
      allow_any_instance_of(described_class).to receive(:send_members)

      described_class.new.perform(blast.id)

      expect(batch_sizes).to all(be <= 2)
      expect(batch_sizes.sum).to eq(5)
    end

    it "does not pipeline skip membership when no skip set exists" do
      post, = audience_post_with_followers(5)
      blast = create(:blast, :just_requested, post:)
      sismember_calls = 0
      allow($redis).to receive(:pipelined).and_wrap_original do |original, &block|
        original.call do |pipe|
          allow(pipe).to receive(:sismember).and_wrap_original do |sismember, *args|
            sismember_calls += 1
            sismember.call(*args)
          end
          block.call(pipe)
        end
      end
      allow_any_instance_of(described_class).to receive(:send_members)

      described_class.new.perform(blast.id)

      expect(sismember_calls).to eq(0)
    end

    it "checks skipped recipients in bounded Redis pipelines" do
      stub_const("PostBlastSending::SKIP_MEMBERSHIP_SLICE_SIZE", 2)
      post, = audience_post_with_followers(5)
      blast = create(:blast, :just_requested, post:)
      skipped_key = RedisKey.blast_skipped_emails(blast.id)
      skipped_email = AudienceMember.find_by!(seller_id: post.seller_id).email
      $redis.sadd(skipped_key, skipped_email)
      pipeline_sizes = []
      allow($redis).to receive(:pipelined).and_wrap_original do |original, &block|
        sismember_count = 0
        result = original.call do |pipe|
          allow(pipe).to receive(:sismember).and_wrap_original do |sismember, *args|
            sismember_count += 1
            sismember.call(*args)
          end
          block.call(pipe)
        end
        pipeline_sizes << sismember_count if sismember_count.positive?
        result
      end
      allow_any_instance_of(described_class).to receive(:send_members)

      described_class.new.perform(blast.id)

      expect(pipeline_sizes).to all(be <= 2)
      expect(pipeline_sizes.sum).to eq(5)
    ensure
      $redis.del(skipped_key) if skipped_key
    end

    it "completes inline blasts without a slice partition" do
      post, = audience_post_with_followers(1)
      blast = create(:blast, :just_requested, post:)
      allow_any_instance_of(described_class).to receive(:send_members)

      described_class.new.perform(blast.id)

      expect(blast.reload.completed_at).to be_present
      expect($redis.exists?(RedisKey.blast_active_slice_partition(blast.id))).to be(false)
    end

    it "sends inline for a blast at or under the split threshold" do
      post, = audience_post_with_followers(2_000) # right at the threshold
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      expect(SendPostBlastEmailsSliceJob.jobs).to be_empty
      expect_sent_count 2_000
      expect(blast.reload.completed_at).to be_present
    end

    it "splits at the Redis-tunable threshold override" do
      post, = audience_post_with_followers(11)
      $redis.set(RedisKey.blast_child_split_threshold, 10)
      $redis.set(RedisKey.blast_child_slice_size, 6) # 11 members -> ceil(11/6) = 2 slices
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      jobs = SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }
      expect(jobs.size).to eq(2)
      expect(jobs.map { _1[3] }).to eq([2, 2])
      expect(jobs.map { _1.last.size }).to eq([6, 5])
      expect(PostSendgridApi.mails).to be_empty
    ensure
      $redis.del(RedisKey.blast_child_split_threshold, RedisKey.blast_child_slice_size)
    end

    it "respects the Redis-tunable slice size" do
      post, = audience_post_with_followers(2_002)
      $redis.set(RedisKey.blast_child_slice_size, 1_000)
      blast = create(:blast, :just_requested, post:)

      described_class.new.perform(blast.id)

      jobs = SendPostBlastEmailsSliceJob.jobs.map { _1["args"] }
      expect(jobs.size).to eq(3)
      expect(jobs.map { _1.last.size }).to eq([1_000, 1_000, 2])
    ensure
      $redis.del(RedisKey.blast_child_slice_size)
    end
  end

  # The provider call holds no locks, so an erasure can commit and run its post-commit recheck while it
  # is in flight. The sent rows written after acceptance must not bring the erased address back.
  describe "recipients rewritten or removed during the provider call" do
    let(:post) { create(:follower_post, :published, seller: @seller) }
    let(:blast) { create(:blast, :just_requested, post:) }
    let!(:erased_follower) { create(:active_follower, user: @seller, email: "erase.me@example.com") }
    let!(:other_follower) { create(:active_follower, user: @seller, email: "other@example.com") }

    def during_provider_call(&hook)
      ran = false
      stub = ->(*, **) { ran ||= (hook.call || true) }
      allow(PostSendgridApi).to receive(:process, &stub)
      allow(PostResendApi).to receive(:process, &stub)
    end

    it "writes no sent row for an address erased during the call, and still writes the other recipients'" do
      account = create(:user, email: "erase.me@example.com")
      erasure = nil
      during_provider_call { erasure = GdprDataErasureService.new(account, performed_by: create(:user)).perform! }

      described_class.new.perform(blast.id)

      expect(erasure[:success]).to be(true)
      expect(SentPostEmail.where(email: "erase.me@example.com")).to be_empty
      expect(SentPostEmail.where(post:).pluck(:email)).to eq(["other@example.com"])
    end

    it "writes no sent row for a member removed during the call, and still writes the other recipients'" do
      during_provider_call { AudienceMember.where(seller: @seller, email: "erase.me@example.com").delete_all }

      described_class.new.perform(blast.id)

      expect(SentPostEmail.where(post:).pluck(:email)).to eq(["other@example.com"])
    end
  end

  def expect_sent_count(count)
    expect(PostSendgridApi.mails.size).to eq(count)
  end

  def expect_sent_email(email, content_match: nil, content_not_match: nil)
    expect(PostSendgridApi.mails[email]).to be_present
    Array.wrap(content_match).each { expect(PostSendgridApi.mails[email][:content]).to match(_1) }
    Array.wrap(content_not_match).each { expect(PostSendgridApi.mails[email][:content]).not_to match(_1) }
  end
end
