# frozen_string_literal: true

describe InstallmentPresenter do
  let(:seller) { create(:named_seller) }

  describe "#new_page_props" do
    let!(:product1) { create(:product_with_digital_versions, name: "Product 1", user: seller) }
    let!(:product2) { create(:product, name: "Product 2", user: seller, archived: true) }
    let!(:membership) { create(:membership_product, name: "Membership product", user: seller) }
    let!(:physical_product) { create(:physical_product, name: "Physical product", user: seller, skus_enabled: true) }
    let!(:sku1) { create(:sku, link: physical_product, name: "Blue - Large") }
    let!(:sku2) { create(:sku, link: physical_product, name: "Green - Small") }
    let!(:installment) { create(:installment, seller:, allow_comments: true) }

    it "returns the correct display_type" do
      expect(described_class.new(seller:, installment:).props[:display_type]).to eq("draft")
    end

    it "lists only the products that have waitlist signups" do
      unpublished = create(:product, name: "Coming soon", user: seller, purchase_disabled_at: Time.current)
      create(:waitlist_entry, product: unpublished, follower: create(:follower, user: seller))
      create(:waitlist_entry, product: create(:product), follower: create(:follower))

      expect(described_class.new(seller:).new_page_props[:context][:waitlist_products]).to eq(
        [{ permalink: unpublished.unique_permalink, name: "Coming soon" }]
      )
    end

    it "lists the seller's emailed posts for the has-not-clicked filter" do
      older = create(:installment, seller:, name: "Older post", published_at: 2.days.ago)
      newer = create(:installment, seller:, name: "Newer post", published_at: 1.day.ago)
      create(:installment, seller:, name: "Profile only", published_at: 1.day.ago, send_emails: false, shown_on_profile: true)
      create(:installment, seller:, name: "Still a draft")
      create(:follower_post, seller:, name: "Followers only", published_at: 1.day.ago)

      expect(described_class.new(seller:).new_page_props[:context][:emailed_posts]).to eq(
        [{ external_id: newer.external_id, name: "Newer post" }, { external_id: older.external_id, name: "Older post" }]
      )
    end

    it "keeps a saved has-not-clicked post in the list even outside the recent window" do
      saved = create(:seller_post, seller:, name: "Old post", published_at: 2.years.ago)
      55.times { |i| create(:seller_post, seller:, name: "Post #{i}", published_at: i.days.ago) }

      context_props = described_class.new(
        seller:,
        installment: create(:seller_post, seller:, json_data: { not_clicked_post_id: saved.external_id })
      ).edit_page_props[:context]

      expect(context_props[:emailed_posts].size).to eq(51)
      expect(context_props[:emailed_posts].first).to eq({ external_id: saved.external_id, name: "Old post" })
    end

    it "keeps the copied email's has-not-clicked post in the list even outside the recent window" do
      saved = create(:seller_post, seller:, name: "Old post", published_at: 2.years.ago)
      51.times { |i| create(:seller_post, seller:, name: "Post #{i}", published_at: i.days.ago) }
      source = create(:seller_post, seller:, json_data: { not_clicked_post_id: saved.external_id })

      context_props = described_class.new(seller:).new_page_props(copy_from: source.external_id)[:context]

      expect(context_props[:emailed_posts].first).to eq({ external_id: saved.external_id, name: "Old post" })
    end

    it "returns necessary props" do
      section = create(:seller_profile_posts_section, seller:)

      props = described_class.new(seller:).new_page_props

      expect(props.keys).to include(:context)
      expect(props[:context].keys).to match_array(%i(audience_types products affiliate_products waitlist_products emailed_posts timezone currency_type countries profile_sections has_scheduled_emails aws_access_key_id s3_url user_id allow_comments_by_default from_tab))
      expect(props[:context][:products]).to match_array(
        [
          {
            permalink: product1.unique_permalink,
            name: "Product 1",
            archived: false,
            variants: [
              {
                id: product1.variants.first.external_id,
                name: "Untitled 1"
              },
              {
                id: product1.variants.second.external_id,
                name: "Untitled 2"
              }
            ]
          },
          {
            permalink: membership.unique_permalink,
            name: "Membership product",
            archived: false,
            variants: [
              {
                id: membership.tiers.sole.external_id,
                name: "Untitled"
              }
            ]
          },
          {
            permalink: physical_product.unique_permalink,
            name: "Physical product",
            archived: false,
            variants: [
              {
                id: sku1.external_id,
                name: "Blue - Large"
              }, {
                id: sku2.external_id,
                name: "Green - Small"
              }
            ]
          }
        ]
      )
      expect(props[:context][:affiliate_products]).to match_array(
        [
          {
            permalink: product1.unique_permalink,
            name: "Product 1",
            archived: false
          },
          {
            permalink: membership.unique_permalink,
            name: "Membership product",
            archived: false
          },
          {
            permalink: physical_product.unique_permalink,
            name: "Physical product",
            archived: false
          }
        ]
      )
      expect(props[:context][:timezone]).to eq(ActiveSupport::TimeZone[seller.timezone].now.strftime("%Z"))
      expect(props[:context][:currency_type]).to eq("usd")
      expect(props[:context][:countries]).to match_array(["United States"] + Compliance::Countries.for_select.map { _1.last }.without("United States"))
      expect(props[:context][:profile_sections]).to eq([{ id: section.external_id, name: nil, add_new_posts: false }])
      expect(props[:context][:has_scheduled_emails]).to be(false)
      expect(props[:context][:user_id]).to eq(seller.external_id)
      expect(props[:context][:allow_comments_by_default]).to be(true)
    end

    it "returns true 'has_scheduled_emails' when seller has scheduled emails" do
      create(:installment, seller:, ready_to_publish: true)
      expect(described_class.new(seller:).new_page_props[:context][:has_scheduled_emails]).to be(true)
    end

    it "returns necessary props with `installment` attribute when `copy_from` is present" do
      reference_installment = create(:product_installment, seller:, link: product1)
      props = described_class.new(seller:).new_page_props(copy_from: reference_installment.external_id)
      expect(props.keys).to match_array(%i(context installment single_customer_recipient))
      expect(props[:installment]).to eq(described_class.new(seller:, installment: reference_installment).props.except(:external_id))
    end

    it "resolves the single-customer recipient from a purchase id" do
      product = create(:product, user: seller)
      purchase = create(:free_purchase, seller:, link: product, email: "buyer@example.com", can_contact: true)

      props = described_class.new(seller:).new_page_props(single_customer_purchase_id: purchase.external_id)

      expect(props[:single_customer_recipient]).to eq(purchase_id: purchase.external_id, email: "buyer@example.com")
    end

    it "omits the single-customer recipient when no purchase id is given" do
      expect(described_class.new(seller:).new_page_props[:single_customer_recipient]).to be_nil
    end
  end

  describe "#edit_page_props" do
    let!(:product) { create(:product_with_digital_versions, name: "Product 1", user: seller) }
    let!(:installment) { create(:installment, seller:, link: product, allow_comments: false) }

    it "returns necessary props" do
      props = described_class.new(seller:, installment:).edit_page_props

      expect(props.keys).to match_array(%i(context installment))
      expect(props[:context].keys).to match_array(%i(audience_types products affiliate_products waitlist_products emailed_posts timezone currency_type countries profile_sections has_scheduled_emails aws_access_key_id s3_url user_id allow_comments_by_default from_tab))
      expect(props[:context][:products]).to match_array(
        [
          {
            permalink: product.unique_permalink,
            name: "Product 1",
            archived: false,
            variants: [
              {
                id: product.variants.first.external_id,
                name: "Untitled 1"
              },
              {
                id: product.variants.second.external_id,
                name: "Untitled 2"
              }
            ]
          }
        ]
      )
      expect(props[:context][:affiliate_products]).to match_array(
        [
          {
            permalink: product.unique_permalink,
            name: "Product 1",
            archived: false
          }
        ]
      )
      expect(props[:context][:timezone]).to eq(ActiveSupport::TimeZone[seller.timezone].now.strftime("%Z"))
      expect(props[:context][:currency_type]).to eq("usd")
      expect(props[:context][:countries]).to match_array(["United States"] + Compliance::Countries.for_select.map { _1.last }.without("United States"))
      expect(props[:context][:profile_sections]).to eq([])
      expect(props[:context][:has_scheduled_emails]).to be(false)
      expect(props[:context][:user_id]).to eq(seller.external_id)
      expect(props[:context][:allow_comments_by_default]).to be(false)
      expect(props[:installment]).to eq(described_class.new(seller:, installment:).props)
    end
  end

  describe "#clicked_urls_props" do
    let(:installment) { create(:installment, seller:, published_at: 1.day.ago) }

    it "returns each full URL without truncation so the UI can show it verbatim" do
      long_url = "example.com/blog/#{"a" * 90}?utm_source=newsletter&utm_campaign=july"
      [["M.a", "[1]"], ["M.b", "[2]"]].each do |mailer_method, mailer_args|
        EmailEngagementDynamoStore.record_click(installment_id: installment.id, mailer_method:, mailer_args:, click_url: "example.com")
      end
      EmailEngagementDynamoStore.record_click(installment_id: installment.id, mailer_method: "M.a", mailer_args: "[1]", click_url: long_url)

      expect(described_class.new(seller:, installment:).clicked_urls_props).to eq([
                                                                                    { url: "example.com", count: 2 },
                                                                                    { url: long_url, count: 1 }
                                                                                  ])
    end

    it "labels clicks on the attachments link as View content" do
      EmailEngagementDynamoStore.record_click(installment_id: installment.id, mailer_method: "M.a", mailer_args: "[1]", click_url: EmailEventInfo::VIEW_ATTACHMENTS_URL)

      expect(described_class.new(seller:, installment:).clicked_urls_props).to eq([{ url: "View content", count: 1 }])
    end
  end

  describe "#props" do
    let(:product) { create(:product, user: seller) }

    let(:installment) { create(:installment, link: product, published_at: 1.day.ago, name: "1 day") }

    before do
      create(:installment_rule, installment:, delayed_delivery_time: 1.day)
    end

    it "includes the necessary installment details" do
      section = create(:seller_profile_posts_section, seller:, shown_posts: [installment.id])
      create(:seller_profile_posts_section, seller:, shown_posts: [create(:installment).id])
      installment.update!(shown_on_profile: true)

      props = described_class.new(seller:, installment:).props

      expect(props).to match(a_hash_including(
        name: "1 day",
        message: installment.message,
        files: [],
        published_at: installment.published_at,
        updated_at: installment.updated_at,
        external_id: installment.external_id,
        stream_only: false,
        call_to_action_text: nil,
        call_to_action_url: nil,
        streamable: false,
        sent_count: nil,
        click_count: 0,
        open_count: 0,
        click_rate: nil,
        open_rate: nil,
        view_count: 0,
        full_url: installment.full_url,
        send_emails: true,
        shown_on_profile: true,
        has_been_blasted: false,
        non_opener_resends: [],
        delivery: nil,
        never_reached_anyone: false,
        can_resend_to_non_openers: true,
        delivery_counts_withheld: false,
        shown_in_profile_sections: [section.external_id]
      ))
      expect(props.keys).to_not include(:published_once_already, :member_cancellation, :new_customers_only, :delayed_delivery_time_duration, :delayed_delivery_time_period, :displayed_delayed_delivery_time_period)
      expect(props.keys).to_not include(:recipient_description, :to_be_published_at)
    end

    it "leaves out clicked URLs, which the list loads only for the post the seller opens" do
      expect(described_class.new(seller:, installment:).props).not_to have_key(:clicked_urls)
    end

    context "delivery state of the latest regular send" do
      it "is nil when the post was never blasted" do
        expect(described_class.new(seller:, installment:).props[:delivery]).to be_nil
      end

      it "is sent once the blast completed" do
        create(:blast, post: installment, completed_at: 5.minutes.ago, delivery_count: 1500)

        expect(described_class.new(seller:, installment:).props[:delivery]).to eq(
          { status: "sent", delivered_count: 1500, remaining_count: nil, scheduled_for: nil, retrying: false }
        )
      end

      it "is sent when every recipient was handed off and only the completion stamp is missing" do
        blast = create(:blast, post: installment, requested_at: 2.days.ago, last_email_delivered_at: 2.days.ago, completed_at: nil, delivery_count: 1500)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 0)

        expect(described_class.new(seller:, installment:).props[:delivery]).to include(status: "sent", remaining_count: nil)
      ensure
        $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
      end

      it "is sending while the last email is inside the stall threshold, with the remaining count when known" do
        blast = create(:blast, post: installment, requested_at: 1.hour.ago, last_email_delivered_at: 10.minutes.ago, completed_at: nil, delivery_count: 6_798)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 16_212)

        expect(described_class.new(seller:, installment:).props[:delivery]).to eq(
          { status: "sending", delivered_count: 6_798, remaining_count: 16_212, scheduled_for: nil, retrying: false }
        )
      ensure
        $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
      end

      it "is incomplete once an unfinished blast has been idle past the stall threshold" do
        create(:blast, post: installment, requested_at: 2.days.ago, started_at: 2.days.ago, first_email_delivered_at: 2.days.ago,
                       last_email_delivered_at: 2.days.ago, completed_at: nil, delivery_count: 6_798)

        expect(described_class.new(seller:, installment:).props[:delivery]).to eq(
          { status: "incomplete", delivered_count: 6_798, remaining_count: nil, scheduled_for: nil, retrying: false }
        )
      end

      it "is stopped with the delivered count, and promises no retry, once a retired newsletter ended the send" do
        create(:blast, post: installment, requested_at: 2.days.ago, started_at: 2.days.ago, first_email_delivered_at: 2.days.ago,
                       last_email_delivered_at: 2.days.ago, completed_at: nil, delivery_count: 6_798,
                       expired_at: 1.day.ago, expiry_reason: PostEmailBlast::EXPIRY_NEWSLETTER_RETIRED)
        Feature.activate(:auto_resume_stalled_post_blasts)

        expect(described_class.new(seller:, installment:).props[:delivery]).to eq(
          { status: "stopped", delivered_count: 6_798, remaining_count: nil, scheduled_for: nil, retrying: false }
        )
      ensure
        Feature.deactivate(:auto_resume_stalled_post_blasts)
      end

      it "promises a retry only while the monitor will resume the blast" do
        blast = create(:blast, post: installment, requested_at: 2.days.ago, started_at: 2.days.ago, first_email_delivered_at: 2.days.ago,
                               last_email_delivered_at: 2.days.ago, completed_at: nil, delivery_count: 6_798)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 16_212)

        Feature.deactivate(:auto_resume_stalled_post_blasts)
        expect(described_class.new(seller:, installment:).props[:delivery]).to include(status: "incomplete", retrying: false)

        Feature.activate(:auto_resume_stalled_post_blasts)
        expect(described_class.new(seller:, installment:).props[:delivery]).to include(status: "incomplete", remaining_count: 16_212, retrying: true)

        blast.update!(requested_at: 15.days.ago)
        installment.blasts.reset
        expect(described_class.new(seller:, installment:).props[:delivery]).to include(status: "incomplete", retrying: false)
      ensure
        $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
        Feature.deactivate(:auto_resume_stalled_post_blasts)
      end

      it "marks an expired non-opener resend so the seller is not told it is still in progress" do
        resend = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 3.days.ago, expired_at: 1.hour.ago, completed_at: nil, delivery_count: 0)

        expect(described_class.new(seller:, installment:).props[:non_opener_resends]).to eq(
          [{ requested_at: resend.requested_at, delivery_count: 0, completed: false, expired: true, open_count: nil, open_rate: nil }]
        )
      end

      it "is expired once the blast ended because the daily quota stayed taken past its content window" do
        create(:blast, post: installment, requested_at: 3.days.ago, started_at: 3.days.ago, expired_at: 1.hour.ago, completed_at: nil, delivery_count: 0)

        expect(described_class.new(seller:, installment:).props[:delivery]).to eq(
          { status: "expired", delivered_count: 0, remaining_count: nil, scheduled_for: nil, retrying: false }
        )
      end

      it "is abandoned, with no limit wording to explain it, when the send job was lost" do
        create(:blast, post: installment, requested_at: 20.days.ago, expired_at: 1.hour.ago, expiry_reason: PostEmailBlast::EXPIRY_ABANDONED, completed_at: nil, first_email_delivered_at: nil, delivery_count: 0)

        props = described_class.new(seller:, installment: installment.reload).props

        expect(props[:delivery]).to eq({ status: "abandoned", delivered_count: 0, remaining_count: nil, scheduled_for: nil, retrying: false })
        expect(props[:never_reached_anyone]).to eq(true)
      end

      it "flags a post as never reached only while every send expired, not when an earlier send delivered" do
        create(:blast, post: installment, requested_at: 5.days.ago, completed_at: 5.days.ago, first_email_delivered_at: 5.days.ago, delivery_count: 3)
        create(:blast, post: installment, requested_at: 3.days.ago, expired_at: 1.hour.ago, completed_at: nil, first_email_delivered_at: nil, delivery_count: 0)

        props = described_class.new(seller:, installment: installment.reload).props

        expect(props[:delivery][:status]).to eq("expired")
        expect(props[:never_reached_anyone]).to eq(false)
      end

      it "flags a post as never reached when its only send expired" do
        create(:blast, post: installment, requested_at: 3.days.ago, expired_at: 1.hour.ago, completed_at: nil, first_email_delivered_at: nil, delivery_count: 0)

        expect(described_class.new(seller:, installment: installment.reload).props[:never_reached_anyone]).to eq(true)
      end

      it "is waiting while the blast is deferred by the daily large-blast quota" do
        blast = create(:blast, :just_requested, post: installment)
        blast.update!(started_at: Time.current)
        run_at = 5.hours.from_now.change(usec: 0)
        $redis.set(RedisKey.blast_quota_deferred_until(blast.id), run_at.utc.iso8601)

        expect(described_class.new(seller:, installment:).props[:delivery]).to eq(
          { status: "waiting", delivered_count: 0, remaining_count: nil, scheduled_for: run_at, retrying: false }
        )
      ensure
        $redis.del(RedisKey.blast_quota_deferred_until(blast.id)) if blast
      end

      it "describes the latest regular blast, not a later non-opener resend" do
        create(:blast, post: installment, requested_at: 2.days.ago, completed_at: 2.days.ago, delivery_count: 900)
        create(:blast, post: installment, recipient_filter: "unopened", requested_at: 1.hour.ago, completed_at: nil, delivery_count: 0)

        expect(described_class.new(seller:, installment:).props[:delivery]).to include(status: "sent", delivered_count: 900)
      end
    end

    context "for a behavior-filtered post" do
      before do
        installment.update!(not_clicked_post_id: "abc", customer_count: 30)
        allow(installment).to receive_messages(unique_open_count: 9, unique_click_count: 3)
      end

      it "withholds every delivery count and rate when the send's size is withheld" do
        blast = create(:blast, post: installment, requested_at: 1.hour.ago, last_email_delivered_at: 10.minutes.ago, completed_at: nil, delivery_count: 30)
        $redis.set(RedisKey.blast_pending_recipients(blast.id), 19)
        create(:blast, post: installment, recipient_filter: "unopened", requested_at: 2.days.ago, started_at: 2.days.ago, completed_at: 2.days.ago, delivery_count: 12)
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 1.day.ago)
        expect(installment).to receive(:delivery_counts_withheld?).with(49).and_return(true)

        props = described_class.new(seller:, installment:).props

        expect(props).to include(sent_count: nil, open_count: 9, open_rate: nil, click_count: 3, click_rate: nil, delivery_counts_withheld: true)
        expect(props[:delivery]).to include(status: "sending", delivered_count: nil, remaining_count: nil)
        expect(props[:non_opener_resends].sole).to include(delivery_count: nil, open_count: 1, open_rate: nil)
      ensure
        $redis.del(RedisKey.blast_pending_recipients(blast.id)) if blast
      end

      it "shows the delivery counts when the send's size is not withheld" do
        create(:blast, post: installment, completed_at: 5.minutes.ago, delivery_count: 30)
        expect(installment).to receive(:delivery_counts_withheld?).with(30).and_return(false)

        props = described_class.new(seller:, installment:).props

        expect(props).to include(sent_count: 30, open_rate: 30.0, click_rate: 10.0, delivery_counts_withheld: false)
        expect(props[:delivery]).to include(delivered_count: 30)
      end
    end

    context "when the installment has non-opener resends" do
      it "returns each unopened blast in non_opener_resends ordered by requested_at" do
        older = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 2.days.ago, started_at: 2.days.ago, completed_at: 2.days.ago, delivery_count: 5)
        newer = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 1.hour.ago, started_at: 1.hour.ago, completed_at: nil, delivery_count: 0)
        create(:blast, post: installment, requested_at: 3.days.ago) # not an unopened resend, must be excluded

        props = described_class.new(seller:, installment:).props

        expect(props[:non_opener_resends]).to eq([
                                                   { requested_at: older.requested_at, delivery_count: 5, completed: true, expired: false, open_count: 0, open_rate: 0.0 },
                                                   { requested_at: newer.requested_at, delivery_count: 0, completed: false, expired: false, open_count: nil, open_rate: nil }
                                                 ])
      end

      it "attributes first opens to a resend by time window and computes the open rate" do
        resend_one = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 3.days.ago, started_at: 3.days.ago, completed_at: 3.days.ago, delivery_count: 4)
        resend_two = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 1.day.ago, started_at: 1.day.ago, completed_at: 1.day.ago, delivery_count: 2)

        # Opened before any resend — belongs to the original send, not attributed to either resend.
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 5.days.ago)
        # Opened between resend one and resend two — attributed to resend one.
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 2.days.ago)
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 2.days.ago)
        # Opened after resend two — attributed to resend two.
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 1.hour.ago)
        # Sent but never opened — counted nowhere.
        create(:creator_contacting_customers_email_info_sent, installment:, purchase: create(:free_purchase, link: product))

        props = described_class.new(seller:, installment:).props

        expect(props[:non_opener_resends]).to eq([
                                                   { requested_at: resend_one.requested_at, delivery_count: 4, completed: true, expired: false, open_count: 2, open_rate: 50.0 },
                                                   { requested_at: resend_two.requested_at, delivery_count: 2, completed: true, expired: false, open_count: 1, open_rate: 50.0 }
                                                 ])
      end

      it "returns a nil open rate when a completed resend delivered zero emails" do
        blast = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 1.day.ago, started_at: 1.day.ago, completed_at: 1.day.ago, delivery_count: 0)

        props = described_class.new(seller:, installment:).props

        expect(props[:non_opener_resends]).to eq([
                                                   { requested_at: blast.requested_at, delivery_count: 0, completed: true, expired: false, open_count: 0, open_rate: nil }
                                                 ])
      end

      it "returns no open count for an Everyone post's resend, whose email_infos only cover buyers" do
        audience_post = create(:audience_post, :published, seller:)
        blast = create(:blast, post: audience_post, recipient_filter: "unopened", requested_at: 1.day.ago, started_at: 1.day.ago, completed_at: 1.day.ago, delivery_count: 3)
        create(:creator_contacting_customers_email_info_opened, installment: audience_post, purchase: create(:free_purchase, link: product), opened_at: 1.hour.ago)

        props = described_class.new(seller:, installment: audience_post).props

        expect(props[:non_opener_resends]).to eq([
                                                   { requested_at: blast.requested_at, delivery_count: 3, completed: true, expired: false, open_count: nil, open_rate: nil }
                                                 ])
      end

      it "does not truncate a completed resend's window at a following in-progress resend" do
        completed = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 3.days.ago, started_at: 3.days.ago, completed_at: 3.days.ago, delivery_count: 4)
        in_progress = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 1.day.ago, started_at: 1.day.ago, completed_at: nil, delivery_count: 0)

        # Opened between the completed resend and the in-progress one.
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 2.days.ago)
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 2.days.ago)
        # Opened AFTER the in-progress resend's request time — still credited to the
        # completed resend, since the in-progress one has no stats yet.
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 2.hours.ago)
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 1.hour.ago)

        props = described_class.new(seller:, installment:).props

        expect(props[:non_opener_resends]).to eq([
                                                   { requested_at: completed.requested_at, delivery_count: 4, completed: true, expired: false, open_count: 4, open_rate: 100.0 },
                                                   { requested_at: in_progress.requested_at, delivery_count: 0, completed: false, expired: false, open_count: nil, open_rate: nil }
                                                 ])
      end

      it "caps the open rate at 100 when straggler original-email opens exceed the resend's deliveries" do
        blast = create(:blast, post: installment, recipient_filter: "unopened", requested_at: 1.day.ago, started_at: 1.day.ago, completed_at: 1.day.ago, delivery_count: 1)
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 2.hours.ago)
        create(:creator_contacting_customers_email_info_opened, installment:, purchase: create(:free_purchase, link: product), opened_at: 1.hour.ago)

        props = described_class.new(seller:, installment:).props

        expect(props[:non_opener_resends]).to eq([
                                                   { requested_at: blast.requested_at, delivery_count: 1, completed: true, expired: false, open_count: 2, open_rate: 100.0 }
                                                 ])
      end
    end

    context "when installment is of type `product`" do
      let!(:installment) { create(:product_installment, seller:, link: product, paid_more_than_cents: 100, paid_less_than_cents: 200, bought_from: "Japan", created_before: "2024-05-30", created_after: "2024-01-01", allow_comments: false) }

      it "includes necessary attributes" do
        props = described_class.new(seller:, installment:).props
        expect(props).to match(a_hash_including(
          external_id: installment.external_id,
          installment_type: "product",
          unique_permalink: product.unique_permalink,
          paid_more_than_cents: 100,
          paid_less_than_cents: 200,
          bought_from: "Japan",
          created_after: Date.parse("2024-01-01"),
          created_before: Date.parse("2024-05-30"),
          allow_comments: false,
        ))
      end
    end

    context "when installment is of type `variant`" do
      let(:variant) { create(:variant, variant_category: create(:variant_category, link: product)) }
      let!(:installment) { create(:variant_installment, seller:, base_variant: variant) }

      it "includes necessary attributes" do
        props = described_class.new(seller:, installment:).props
        expect(props).to match(a_hash_including(
          installment_type: "variant",
          variant_external_id: variant.external_id
        ))
      end
    end

    context "when installment is of type `seller`" do
      let(:variant) { create(:variant, variant_category: create(:variant_category, link: product)) }
      let(:product2) { create(:product, user: seller) }
      let!(:installment) { create(:seller_installment, seller:, bought_products: [product.unique_permalink], bought_variants: [variant.external_id], not_bought_products: [product2.unique_permalink]) }

      it "includes necessary attributes" do
        props = described_class.new(seller:, installment:).props
        expect(props).to match(a_hash_including(
          installment_type: "seller",
          bought_products: [product.unique_permalink],
          bought_variants: [variant.external_id],
          not_bought_products: [product2.unique_permalink]
        ))
      end
    end

    context "when installment is of type `follower`" do
      let!(:installment) { create(:follower_installment, seller:) }

      it "includes necessary attributes" do
        expect(described_class.new(seller:, installment:).props[:installment_type]).to eq("follower")
      end
    end

    context "when installment is of type `audience`" do
      let!(:installment) { create(:audience_installment, seller:) }

      it "includes necessary attributes" do
        expect(described_class.new(seller:, installment:).props[:installment_type]).to eq("audience")
      end
    end

    context "when installment is of type `affiliate`" do
      let!(:installment) { create(:affiliate_installment, seller:, affiliate_products: [product.unique_permalink]) }

      it "includes necessary attributes" do
        expect(described_class.new(seller:, installment:).props).to match(a_hash_including(
          installment_type: "affiliate",
          affiliate_products: [product.unique_permalink]
        ))
      end
    end

    context "when installment is not published" do
      before do
        installment.update!(published_at: nil)
      end

      it "includes appropriate 'recipient_description' for a seller type installment" do
        installment.update!(installment_type: Installment::SELLER_TYPE)

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Your customers")
      end

      it "includes appropriate 'recipient_description' for a product type installment" do
        installment.update!(installment_type: Installment::PRODUCT_TYPE)

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Customers of #{product.name}")
      end

      it "includes appropriate 'recipient_description' for a variant type installment" do
        variant = create(:variant)
        installment.update!(installment_type: Installment::VARIANT_TYPE, base_variant: variant)

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Customers of #{product.name} - #{variant.name}")
      end

      it "includes appropriate 'recipient_description' for a follower type installment" do
        installment.update!(installment_type: Installment::FOLLOWER_TYPE)

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Your followers")
      end

      it "includes appropriate 'recipient_description' for an audience type installment" do
        installment.update!(installment_type: Installment::AUDIENCE_TYPE)

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Your customers and followers")
      end

      it "includes appropriate 'recipient_description' for an affiliate type installment" do
        installment.update!(installment_type: Installment::AFFILIATE_TYPE)

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Your affiliates")
      end

      it "includes appropriate 'recipient_description' for an affiliate product post" do
        installment.update!(installment_type: Installment::AFFILIATE_TYPE, affiliate_products: [product.unique_permalink])

        props = described_class.new(seller:, installment:).props

        expect(props[:recipient_description]).to eq("Affiliates of #{product.name}")
      end

      context "when installment is scheduled" do
        it "includes 'to_be_published_at'" do
          installment.update!(ready_to_publish: true)
          props = described_class.new(seller:, installment:).props

          expect(props[:to_be_published_at]).to eq(installment.installment_rule.to_be_published_at)
        end
      end

      context "when installment is in draft" do
        it "does not include 'to_be_published_at'" do
          props = described_class.new(seller:, installment:).props

          expect(props).to_not have_key(:to_be_published_at)
        end
      end
    end

    context "for a workflow installment" do
      let(:workflow) { create(:workflow, seller:, link: product) }

      before do
        installment.update!(workflow:)
      end

      it "includes additional workflow-related details" do
        props = described_class.new(seller:, installment:).props

        expect(props).to match(a_hash_including(
          published_once_already: true,
          member_cancellation: false,
          new_customers_only: false,
          delayed_delivery_time_duration: 24,
          delayed_delivery_time_period: "hour",
          displayed_delayed_delivery_time_period: "Hours"
        ))
        expect(props.keys).to_not include(:clicked_urls, :view_count, :full_url, :recipient_description, :to_be_published_at)
      end
    end
  end

  describe "#list_props" do
    let(:installment) { create(:installment, seller:, name: "Post", message: "<p>Body text</p>") }

    it "leaves out the email body and its files, which only the edit form reads" do
      presenter = described_class.new(seller:, installment:)

      expect(presenter.props).to include(message: "<p>Body text</p>")
      expect(presenter.list_props).not_to have_key(:message)
      expect(presenter.list_props).not_to have_key(:files)
      expect(presenter.list_props).to eq(presenter.props.except(:message, :files))
    end
  end
end
