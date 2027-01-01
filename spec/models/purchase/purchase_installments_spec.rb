# frozen_string_literal: true

require "spec_helper"

describe "PurchaseInstallments", :vcr do
  include CurrencyHelper
  include ProductsHelper

  describe ".product_installments" do
    it "can return installments for several purchases" do
      product = create(:product)
      variant = create(:variant, variant_category: create(:variant_category, link: product))
      purchase_1 = create(:purchase, link: product, variant_attributes: [variant], price_cents: 100)
      installment_1 = create(:installment, link: product, published_at: 30.minutes.ago)
      create(:creator_contacting_customers_email_info_sent, purchase: purchase_1, installment: installment_1)

      seller_post = create(:seller_installment, seller: product.user, published_at: 15.minutes.ago, json_data: { bought_products: [product.unique_permalink, create(:product).unique_permalink] })
      create(:creator_contacting_customers_email_info_sent, purchase: purchase_1, installment: seller_post)

      seller_post_2 = create(:seller_installment, seller: product.user, published_at: 20.minutes.ago,
                                                  json_data: { bought_products: [product.unique_permalink, create(:product).unique_permalink] })
      create(:creator_contacting_customers_email_info_sent,
             purchase: create(:purchase, link: create(:product, user: product.user), email: purchase_1.email),
             installment: seller_post_2)

      seller_post_for_variant = create(:seller_installment, seller: product.user, published_at: 25.minutes.ago, json_data: { bought_products: [create(:product).unique_permalink], bought_variants: [variant.external_id] })
      create(:creator_contacting_customers_email_info_sent, purchase: purchase_1, installment: seller_post_for_variant)

      create(:seller_installment, seller: product.user, published_at: Time.current, json_data: { bought_products: [create(:product).unique_permalink, create(:product).unique_permalink] })

      profile_only_post = create(:installment, link: product, shown_on_profile: true, send_emails: false, published_at: 5.minutes.ago, paid_more_than_cents: 100)
      profile_only_post_2 = create(:installment, link: product, shown_on_profile: true, send_emails: false, published_at: 35.minutes.ago) # Published before purchase
      purchase_2 = create(:purchase)
      installment_2 = create(:installment, link: purchase_2.link, published_at: Time.current)
      create(:creator_contacting_customers_email_info_sent, purchase: purchase_2, installment: installment_2)
      create(:purchase, link: product, email: purchase_2.email)
      purchase_3 = create(:purchase)
      installment_3 = create(:installment, link: purchase_3.link, published_at: Time.current)
      create(:creator_contacting_customers_email_info_sent, purchase: purchase_3, installment: installment_3, sent_at: 4.minutes.from_now)

      profile_only_seller_post = create(:seller_installment, send_emails: false, shown_on_profile: true, seller: purchase_3.link.user, published_at: 10.minutes.ago, json_data: { bought_products: [purchase_3.link.unique_permalink, create(:product).unique_permalink] })

      create(:seller_installment, send_emails: false, shown_on_profile: true, seller: create(:user), published_at: Time.current)

      expect(Purchase.product_installments(purchase_ids: [purchase_1.id, purchase_3.id])).to match_array([installment_3, profile_only_post, profile_only_seller_post, seller_post, seller_post_2, seller_post_for_variant, installment_1, profile_only_post_2])
      expect(Purchase.product_installments(purchase_ids: [purchase_2.id])).to eq([installment_2])
    end

    it "returns fully-loaded records for profile-only seller posts" do
      # The buyer-filter pass over a seller's profile-only posts runs on slim
      # rows (only the columns the filters read) to avoid materializing every
      # post's LONGTEXT message body for prolific sellers (#6009). The posts
      # handed back to callers must still be full records — serializers read
      # `message` and other unselected columns, which would raise
      # MissingAttributeError on a slim row.
      purchase = create(:purchase)
      post = create(:seller_installment, send_emails: false, shown_on_profile: true, seller: purchase.link.user, published_at: 10.minutes.ago,
                                         message: "full message body")

      posts = Purchase.product_installments(purchase_ids: [purchase.id])

      expect(posts).to eq([post])
      expect(posts.first.message).to eq("full message body")
    end

    it "returns fully-loaded records for emailed seller posts" do
      # Same slim-then-reload split as the profile-only seller posts above: the
      # buyer-filter pass runs on slim rows so the join against email_infos does
      # not drag every post's LONGTEXT message body along, and the records handed
      # back must still be full rows. A slim row would raise
      # MissingAttributeError as soon as a serializer read `message`.
      purchase = create(:free_purchase)
      post = create(:seller_installment, seller: purchase.seller, published_at: 10.minutes.ago,
                                         message: "emailed message body")
      create(:creator_contacting_customers_email_info_sent, purchase:, installment: post)

      posts = Purchase.product_installments(purchase_ids: [purchase.id])

      expect(posts).to eq([post])
      expect(posts.first.message).to eq("emailed message body")
      # The email_infos timestamps are what the final sort orders on, so they
      # have to survive the reload alongside the full installment columns.
      expect(posts.first.sent_at).to be_present
    end

    it "keeps emailed seller posts the buyer's filters reject out of the results" do
      # The filter pass decides from slim rows; only the survivors are reloaded.
      # A post targeted at a product this buyer never bought must be dropped by
      # that pass rather than reappearing via the reload.
      purchase = create(:free_purchase)
      other_product = create(:product, user: purchase.seller)
      rejected_post = create(:seller_installment, seller: purchase.seller, published_at: 10.minutes.ago,
                                                  bought_products: [other_product.unique_permalink])
      create(:creator_contacting_customers_email_info_sent, purchase:, installment: rejected_post)

      expect(Purchase.product_installments(purchase_ids: [purchase.id])).to be_empty
    end

    it "drives the emailed seller post reload from the buyer's email_infos rows" do
      # `email_infos` carries one row per email sent, so a post with a large
      # recipient list turns it into a fan-out table. Reached from
      # `installments` the optimizer walks every recipient row of every
      # candidate post and that reload dominates the request. The buyer's own
      # rows are the small side, so the reload has to start from them.
      purchase = create(:free_purchase)
      post = create(:seller_installment, seller: purchase.seller, published_at: 10.minutes.ago,
                                         message: "emailed message body")
      create(:creator_contacting_customers_email_info_sent, purchase:, installment: post)

      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].to_s.match?(/\bemail_infos\b/) }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        Purchase.product_installments(purchase_ids: [purchase.id])
      end

      reload = statements.find { |sql| sql.include?("installments.*") && sql.include?("email_infos.sent_at") }
      expect(reload).to be_present
      expect(reload).to include("FROM (SELECT")
      # MySQL 8.4 merges a derived table by default, which puts `installments`
      # back as the driving table and walks every recipient row of every
      # candidate post — the same fan-out this subquery exists to avoid. The
      # hint has to survive into the SQL.
      expect(reload).to include("/*+ NO_MERGE(email_infos) */")
    end

    it "returns one post per (purchase, installment) pair in the emailed seller reload" do
      # The reload reads the buyer's email_info rows, so a buyer who was emailed
      # the same post for two of their purchases gets that post twice, exactly as
      # when the query drove from `installments`. Nothing dedupes here: the
      # caller keys the posts by purchase.
      product = create(:product)
      first_purchase = create(:free_purchase, link: product)
      second_purchase = create(:free_purchase, link: product)
      post = create(:seller_installment, seller: product.user, published_at: 10.minutes.ago)
      [first_purchase, second_purchase].each do |purchase|
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: post)
      end

      posts = Purchase.product_installments(purchase_ids: [first_purchase.id, second_purchase.id])

      expect(posts.map(&:id)).to eq([post.id, post.id])
    end

    it "drops an emailed seller post that was unpublished after the filter pass" do
      # The reload re-asserts the scope's live predicates, so a post the buyer's
      # filter pass accepted but which was unpublished in between cannot reach
      # the sort with a stale published_at.
      purchase = create(:free_purchase)
      post = create(:seller_installment, seller: purchase.seller, published_at: 10.minutes.ago)
      create(:creator_contacting_customers_email_info_sent, purchase:, installment: post)

      # The scope serves both passes, so only unpublish on the second one: the
      # post stays live for the filter pass and is gone when the reload runs,
      # which is the race this example is about.
      calls = 0
      allow(Installment).to receive(:seller_posts_with_sent_emails).and_wrap_original do |original, *args|
        calls += 1
        post.update_columns(published_at: nil) if calls == 2
        original.call(*args)
      end

      expect(Purchase.product_installments(purchase_ids: [purchase.id])).to be_empty
    end

    it "loads each purchase's filter inputs once for the batch" do
      # The buyer filter reads `variant_attributes` and the license chain
      # (subscription -> original_purchase -> license for a renewal charge), so the
      # batch preloads all three for every purchase at once.
      product = create(:product)
      variant = create(:variant, variant_category: create(:variant_category, link: product))
      subscription = create(:subscription, link: product)
      original_purchase = create(:purchase, :with_license, link: product, variant_attributes: [variant],
                                                           subscription:, is_original_subscription_purchase: true,
                                                           email: "member@example.com")
      renewals = Array.new(3) do
        create(:purchase, link: product, variant_attributes: [variant], subscription:,
                          is_original_subscription_purchase: false, email: original_purchase.email)
      end
      other_product = create(:product)
      rejected_post = create(:seller_installment, seller: product.user, published_at: 10.minutes.ago,
                                                  bought_products: [other_product.unique_permalink])
      create(:creator_contacting_customers_email_info_sent, purchase: original_purchase, installment: rejected_post)
      visible_post = create(:seller_installment, seller: product.user, published_at: 20.minutes.ago,
                                                 bought_products: [product.unique_permalink])
      create(:creator_contacting_customers_email_info_sent, purchase: original_purchase, installment: visible_post)

      per_purchase_lookups = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        next unless sql.start_with?("SELECT")

        per_purchase_lookups << sql if sql.match?(/FROM `purchases`.*LIMIT 1\z/) ||
                                       sql.match?(/`base_variants_purchases`\.`purchase_id` = \d+/) ||
                                       sql.match?(/`subscriptions`\.`id` = \d+ LIMIT 1\z/) ||
                                       sql.match?(/`licenses`\.`purchase_id` = \d+ LIMIT 1\z/)
      end

      installments = nil
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        installments = Purchase.product_installments(purchase_ids: ([original_purchase] + renewals).map(&:id))
      end

      expect(per_purchase_lookups).to be_empty,
                                      "expected the batch to be preloaded, got per-purchase lookups:\n#{per_purchase_lookups.join("\n")}"
      expect(installments.map(&:id)).to eq([visible_post.id])
    end

    it "resolves 'hasn't bought' permalinks once for the whole batch instead of once per post" do
      # Each seller post with a "hasn't bought X" filter needs those permalinks
      # resolved to link ids before its exclusion probe can run. Resolving them
      # inside the per-post filter pass issues one single-permalink `Link` read
      # per (post, purchase) pair, which is what timed a mobile library read out
      # at the 120s Rack::Timeout ceiling in production (97 identical single-
      # permalink reads inside one request's last 100 SQL statements). One
      # lookup for the batch is all it takes.
      product = create(:product)
      purchase = create(:free_purchase, link: product)
      not_bought_products = Array.new(30) { create(:product, user: product.user).unique_permalink }
      posts = Array.new(30) do |index|
        post = create(:seller_installment, seller: product.user, published_at: (index + 1).minutes.ago,
                                           not_bought_products: [not_bought_products[index]])
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: post)
        post
      end

      permalink_lookups = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        permalink_lookups << sql if sql.include?("FROM `links` WHERE `links`.`unique_permalink`")
      end

      installments = nil
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        installments = Purchase.product_installments(purchase_ids: [purchase.id])
      end

      expect(installments.map(&:id)).to match_array(posts.map(&:id))
      expect(permalink_lookups.size).to be <= 1,
                                        "expected the batch to resolve 'hasn't bought' permalinks once, got #{permalink_lookups.size} reads:\n#{permalink_lookups.first(5).join("\n")}"
    end

    context "when purchased product(s) have should_show_all_posts enabled" do
      let(:enabled_product) { create(:product, should_show_all_posts: true) }
      let(:enabled_product_variant) { create(:variant, variant_category: create(:variant_category, link: enabled_product)) }
      let(:enabled_purchase) { create(:purchase, link: enabled_product, seller: enabled_product.user) }
      let(:enabled_purchase_with_variant) { create(:purchase, link: enabled_product, variant_attributes: [enabled_product_variant]) }

      it "returns all posts for purchases of products" do
        enabled_product_post = create(:installment, link: enabled_product, published_at: 1.day.ago)
        create(:installment, link: enabled_product, published_at: 1.day.ago, created_before: enabled_purchase.created_at - 1.hour)
        enabled_product_variant_post = create(:variant_installment, link: enabled_product, published_at: 1.day.ago, base_variant: enabled_product_variant)
        multi_product_post = create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago, bought_products: [enabled_product.unique_permalink])
        multi_product_variant_post = create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago, bought_products: [create(:product, user: enabled_product.user).unique_permalink], bought_variants: [enabled_product_variant.external_id])
        create(:creator_contacting_customers_email_info_sent, purchase: enabled_purchase, installment: enabled_product_post)

        disabled_product = create(:product, should_show_all_posts: false)
        disabled_product_variant = create(:variant, variant_category: create(:variant_category, link: enabled_product))
        disabled_purchase = create(:purchase, link: disabled_product, seller: disabled_product.user)
        disabled_purchase_with_variant = create(:purchase, link: disabled_product, variant_attributes: [disabled_product_variant])
        create(:installment, link: disabled_product, published_at: 1.day.ago)
        create(:variant_installment, link: disabled_product, published_at: 1.day.ago, base_variant: disabled_product_variant)
        create(:seller_installment, seller: disabled_product.user, published_at: 1.day.ago, bought_products: [disabled_product.unique_permalink])
        create(:seller_installment, seller: disabled_product.user, published_at: 1.day.ago, bought_products: [disabled_product.unique_permalink], bought_variants: [disabled_product_variant.external_id])

        expect(Purchase.product_installments(purchase_ids: [disabled_purchase.id, disabled_purchase_with_variant.id])).to be_empty
        expect(Purchase.product_installments(purchase_ids: [enabled_purchase.id]).map(&:id)).to match_array [enabled_product_post, multi_product_post].map(&:id)
        expect(Purchase.product_installments(purchase_ids: [enabled_purchase_with_variant.id]).map(&:id)).to match_array [enabled_product_post, enabled_product_variant_post, multi_product_post, multi_product_variant_post].map(&:id)
        expect(Purchase.product_installments(purchase_ids: [enabled_purchase.id, enabled_purchase_with_variant.id, disabled_purchase.id, disabled_purchase_with_variant.id]).map(&:id)).to match_array [enabled_product_post, enabled_product_variant_post, multi_product_post, multi_product_variant_post].map(&:id)
      end

      it "includes untargeted seller-wide past posts but excludes posts targeted at OTHER products/variants" do
        # Seller-wide post with no product/variant targeting: a should_show_all_posts
        # buyer (e.g. a member) is entitled to it even without an email_info row
        # (gumroad-private#749).
        untargeted_seller_post = create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago)
        # Posts targeted at a DIFFERENT product/variant must still be excluded.
        create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago, bought_products: [create(:product).unique_permalink])
        create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago, bought_variants: [create(:variant).external_id])

        expect(Purchase.product_installments(purchase_ids: [enabled_purchase.id, enabled_purchase_with_variant.id]).map(&:id))
          .to eq([untargeted_seller_post.id])
      end

      it "surfaces an untargeted seller-wide post to a member who was never emailed it (gumroad-private#749)" do
        # Reproduces the reported bug: two members of the same should_show_all_posts
        # product, only one of whom received the email for a seller-wide post.
        seller = enabled_product.user
        emailed_member = create(:purchase, link: enabled_product, seller:)
        non_emailed_member = create(:purchase, link: enabled_product, seller:)
        seller_wide_post = create(:seller_installment, seller:, published_at: 1.day.ago)
        create(:creator_contacting_customers_email_info_sent, purchase: emailed_member, installment: seller_wide_post)

        # Before the fix, only the emailed member saw it. Now both do.
        expect(Purchase.product_installments(purchase_ids: [emailed_member.id]).map(&:id)).to include(seller_wide_post.id)
        expect(Purchase.product_installments(purchase_ids: [non_emailed_member.id]).map(&:id)).to include(seller_wide_post.id)
      end

      it "still hides an untargeted seller-wide post that fails the post's audience filters" do
        # The entitlement relaxation must NOT bypass purchase_passes_filters: a post
        # restricted to customers created after a date the buyer pre-dates stays hidden.
        create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago,
                                    created_after: (enabled_purchase.created_at + 1.day).to_date.to_s)

        expect(Purchase.product_installments(purchase_ids: [enabled_purchase.id])).to eq []
      end

      it "never surfaces a private single-recipient one-off email seller-wide (gumroad-private#749 guard)" do
        # A one-off email is a seller-type post with no targeting; it must stay
        # private to its single recipient and NOT leak to other should_show_all_posts buyers.
        other_buyer = create(:purchase, link: enabled_product, seller: enabled_product.user)
        one_off = create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago, single_recipient_email: true)
        one_off.update!(json_data: one_off.json_data.merge("single_recipient_purchase_id" => other_buyer.id))

        expect(one_off.single_recipient_email?).to be(true) # guard: fixture sets the real flag
        expect(Purchase.product_installments(purchase_ids: [enabled_purchase.id]).map(&:id)).not_to include(one_off.id)
      end

      it "does not leak an untargeted seller-wide post across sellers in a mixed batch (gumroad-private#749 guard)" do
        # product_installments can be called with purchases from multiple sellers.
        # A seller-wide post belongs to ONE seller and must not surface for another
        # seller's buyer just because that buyer's product has should_show_all_posts.
        other_seller_product = create(:product, should_show_all_posts: true)
        other_seller_purchase = create(:purchase, link: other_seller_product, seller: other_seller_product.user)
        sellerA_post = create(:seller_installment, seller: enabled_product.user, published_at: 1.day.ago)

        result = Purchase.product_installments(purchase_ids: [enabled_purchase.id, other_seller_purchase.id]).map(&:id)
        expect(result).to include(sellerA_post.id) # visible to seller A's own buyer
        # and NOT visible to the other seller's buyer: confirm by querying that buyer alone
        expect(Purchase.product_installments(purchase_ids: [other_seller_purchase.id]).map(&:id)).not_to include(sellerA_post.id)
      end

      context "with a restarted subscription" do
        let(:product) { create(:membership_product, should_show_all_posts: true) }
        let(:purchase) { create(:membership_purchase, link: product, created_at: 30.days.ago) }
        let(:subscription) { purchase.subscription }
        let(:workflow) { create(:product_workflow, seller: product.user, link: product, published_at: 2.months.ago) }

        let!(:regular_post) { create(:installment, link: product, published_at: 1.week.ago) }

        let!(:emailed_workflow_installment) do
          installment = create(:workflow_installment, workflow:, link: product, published_at: 2.months.ago)
          installment.installment_rule.update!(delayed_delivery_time: 1.day.to_i)
          create(:creator_contacting_customers_email_info_sent, purchase:, installment:)
          installment
        end

        let!(:non_emailed_workflow_installment) do
          installment = create(:workflow_installment, workflow:, link: product, published_at: 2.months.ago)
          installment.installment_rule.update!(delayed_delivery_time: 60.days.to_i)
          installment
        end

        let(:deactivated_at) { 10.days.ago }
        let(:resubscribed_at) { 2.days.ago }

        before do
          subscription.update!(deactivated_at: nil)
          create(:subscription_event, subscription:, event_type: :deactivated, occurred_at: deactivated_at)
          create(:subscription_event, subscription:, event_type: :restarted, occurred_at: resubscribed_at)
        end

        it "shows non-workflow posts for restarted subscriptions" do
          installments = Purchase.product_installments(purchase_ids: [purchase.id])
          expect(installments.map(&:id)).to include(regular_post.id)
        end

        it "shows workflow installments that were already emailed" do
          installments = Purchase.product_installments(purchase_ids: [purchase.id])
          expect(installments.map(&:id)).to include(emailed_workflow_installment.id)
        end

        it "does not show workflow installments that have not been emailed" do
          installments = Purchase.product_installments(purchase_ids: [purchase.id])
          expect(installments.map(&:id)).not_to include(non_emailed_workflow_installment.id)
        end
      end
    end
  end

  describe "#product_installments" do
    before do
      @seller = create(:user)
      @product = create(:product, user: @seller)
    end

    describe "link installments" do
      before do
        @post1 = create(:installment, link: @product, published_at: 1.week.ago)
        @post2 = create(:installment, link: @product, published_at: 1.hour.ago)
        @post3 = create(:installment, link: @product)
        @post4 = create(:installment, link: @product, published_at: 1.week.ago, deleted_at: Time.current)
        @profile_only_post = create(:installment, link: @product, shown_on_profile: true, send_emails: false, published_at: 1.hour.ago)
      end

      it "only includes published installments" do
        purchase = create(:purchase, link: @product, created_at: Time.current, price_cents: 100)
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: @post2)
        installments = purchase.product_installments
        expect(installments.count).to eq(2)
        expect(installments.include?(@post1)).to be(false)
        expect(installments.include?(@post2)).to be(true)
        expect(installments.include?(@post3)).to be(false)
        expect(installments.include?(@post4)).to be(false)
        expect(installments.include?(@profile_only_post)).to be(true)
      end

      describe "variant installments" do
        it "only includes installments from the purchased variant" do
          category = create(:variant_category, title: "title", link: @product)
          variant1 = create(:variant, variant_category: category, name: "V1")
          variant2 = create(:variant, variant_category: category, name: "V1")
          variant_installment1 = create(:installment, link: @product, base_variant: variant1, installment_type: "variant", published_at: Time.current)
          create(:installment, link: @product, base_variant: variant2, installment_type: "variant", published_at: 5.minutes.ago)
          variant1_profile_only_post = create(:installment, link: @product, shown_on_profile: true, send_emails: false, base_variant: variant1, installment_type: "variant", published_at: 10.minutes.ago)

          purchase = create(:purchase, link: @product, created_at: Time.current, price_cents: 100)
          purchase.variant_attributes << variant1
          create(:creator_contacting_customers_email_info_sent, purchase:, installment: @post2, sent_at: 3.hours.from_now)
          create(:creator_contacting_customers_email_info_sent, purchase:, installment: variant_installment1, sent_at: 4.hours.from_now)
          installments = purchase.product_installments
          expect(installments).to eq([variant_installment1, @post2, variant1_profile_only_post, @profile_only_post])

          variant_purchase = create(:purchase, link: @product)
          variant_purchase.variant_attributes << variant1

          variants_specific_seller_post = create(:seller_installment, seller: @product.user, published_at: 5.hours.ago)
          variants_specific_seller_post.bought_variants = [variant1.external_id, create(:variant, variant_category: category).external_id]
          variants_specific_seller_post.save!
          create(:creator_contacting_customers_email_info_sent, purchase: variant_purchase, installment: variants_specific_seller_post, sent_at: 1.week.ago)

          profile_only_seller_post = create(:seller_installment, send_emails: false, shown_on_profile: true, seller: @product.user, published_at: 6.hours.ago)
          profile_only_seller_post.bought_variants = [variant1.external_id, create(:variant, variant_category: category).external_id]
          profile_only_seller_post.save!

          seller_post_other_variants = create(:seller_installment, send_emails: false, shown_on_profile: true, seller: @product.user, published_at: Time.current)
          seller_post_other_variants.bought_variants = [variant2. external_id, create(:variant, variant_category: category).external_id]
          seller_post_other_variants.save!

          installments = variant_purchase.product_installments
          expect(installments).to eq([variant1_profile_only_post, @profile_only_post, profile_only_seller_post, variants_specific_seller_post])
        end
      end
    end

    describe "workflow installments" do
      it "gets installments only from product workflow" do
        @product.update!(should_show_all_posts: true)

        product_workflow = create(:workflow, seller: @seller, link: @product, created_at: 1.week.ago)
        seller_workflow = create(:workflow, seller: @seller, link: nil, created_at: 1.week.ago)
        installment1 = create(:installment, workflow: seller_workflow, published_at: Time.current)
        create(:installment_rule, installment: installment1, delayed_delivery_time: 3.days)
        installment2 = create(:installment, link: @product, workflow: product_workflow, published_at: Time.current)
        create(:installment_rule, installment: installment2, delayed_delivery_time: 3.days)
        installment3 = create(:installment, link: @product, workflow: product_workflow, published_at: Time.current)
        create(:installment_rule, installment: installment3, delayed_delivery_time: 1.day)
        installment4 = create(:installment, link: @product, workflow: product_workflow, published_at: Time.current)
        create(:installment_rule, installment: installment4, delayed_delivery_time: 3.days)

        purchase = create(:purchase, link: @product, created_at: 5.days.ago, price_cents: 100)
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: installment2)
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: installment3)
        installments = purchase.product_installments
        expect(installments.count).to eq(2)
        expect(installments.include?(installment1)).to be(false)
        expect(installments.include?(installment2)).to be(true)
        expect(installments.include?(installment3)).to be(true)
        expect(installments.include?(installment4)).to be(false)
      end
    end

    describe "link and workflow" do
      it "includes installments in the correct order" do
        @product.update!(should_show_all_posts: true)

        installment1 = create(:installment, link: @product, published_at: 2.days.ago)
        past_installment = create(:installment, link: @product, published_at: 1.week.ago)
        workflow = create(:workflow, seller: @seller, link: @product, created_at: 1.week.ago)
        workflow_installment = create(:installment, workflow:, published_at: 1.day.ago)
        create(:installment_rule, installment: workflow_installment, delayed_delivery_time: 1.day)
        create(:installment, workflow:, link: @product, published_at: 1.day.ago)
        profile_only_installment = create(:installment, link: @product, shown_on_profile: true, send_emails: false, published_at: 1.minutes.ago)

        purchase = create(:purchase, link: @product, created_at: 2.days.ago, price_cents: 100)
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: installment1, sent_at: 2.minute.ago)
        create(:creator_contacting_customers_email_info_opened, purchase:, installment: workflow_installment, sent_at: 1.hour.ago, opened_at: 5.minutes.ago)
        installments = purchase.product_installments
        expect(installments).to eq([profile_only_installment, installment1, workflow_installment, past_installment])
      end
    end

    describe "mobile api" do
      before do
        @product = create(:product)
        @product.product_files << create(
          :product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4"
        )
        @purchase = create(:purchase_with_balance, link: @product)
      end

      it "does not throw an exception when a url redirect for a purchase is nil" do
        @purchase.url_redirect = nil
        @purchase.save!
        expect { @purchase.json_data_for_mobile }.not_to raise_error
      end

      it "returns update information if available" do
        good_installment = create(:installment, link: @product, published_at: Time.current, name: "Good installment")
        create(:installment, link: @product, published_at: 10.hours.ago, name: "old published installment")
        create(:installment, link: @product, published_at: Time.current, deleted_at: Time.current, name: "deleted installment")
        create(:installment, link: @product, name: "should not appear")
        create(:creator_contacting_customers_email_info_sent, purchase: @purchase, installment: good_installment)
        json_data = @purchase.json_data_for_mobile
        expect(json_data[:updates_data]).to eq nil
        expect(json_data[:product_updates_data].as_json).to eq [good_installment.installment_mobile_json_data(purchase: @purchase)].as_json
      end

      it "returns subscription expiration information for a subscription purchase" do
        purchase = create(:membership_purchase)
        ended_at = 1.day.ago
        subscription = purchase.subscription
        subscription.update!(deactivated_at: ended_at, failed_at: ended_at)

        json_data = purchase.json_data_for_mobile

        expect(json_data[:subscription_data]).to be_present
        expect(json_data[:subscription_data][:subscribed_at]).to eq subscription.created_at.as_json
        expect(json_data[:subscription_data][:id]).to eq subscription.external_id

        expect(json_data[:subscription_data][:ended_at]).to eq ended_at.as_json
        expect(json_data[:subscription_data][:ended_reason]).to eq "failed_payment"
      end
    end

    describe "creator api" do
      before do
        @free_purchase = create(:purchase, link: create(:product, price_range: "0+"), price_cents: 0, stripe_transaction_id: nil, stripe_fingerprint: nil)
        @paid_purchase = create(:purchase)
      end

      it "returns the correct json format for free purchase" do
        json_response = @free_purchase.as_json(creator_app_api: true)
        expect(json_response[:email]).to eq @free_purchase.email
        expect(json_response[:timestamp]).to eq "less than a minute ago"
        expect(json_response[:created_at]).to eq @free_purchase.created_at
        expect(json_response[:price]).to eq "$0"
        expect(json_response[:link_name]).to eq @free_purchase.link.name
        expect(json_response[:alert]).to eq "New download of #{@free_purchase.link.name}"
      end

      it "returns the correct json format for nonfree purchase" do
        @paid_purchase = create(:purchase)
        json_response = @paid_purchase.as_json(creator_app_api: true)
        expect(json_response[:email]).to eq @paid_purchase.email
        expect(json_response[:timestamp]).to eq "less than a minute ago"
        expect(json_response[:created_at]).to eq @paid_purchase.created_at
        expect(json_response[:price]).to eq "$1"
        expect(json_response[:link_name]).to eq @paid_purchase.link.name
        expect(json_response[:alert]).to eq "New sale of #{@paid_purchase.link.name} for #{@paid_purchase.formatted_total_price}"
      end
    end

    it "calls class method .product_installments for current purchase" do
      purchase = create(:purchase)
      installments_double = double
      expect(Purchase).to receive(:product_installments).with(purchase_ids: [purchase.id]).and_return(installments_double)
      expect(purchase.product_installments).to eq(installments_double)
    end
  end

  describe "#update_json_data_for_mobile" do
    let(:user) { create(:user, credit_card: create(:credit_card)) }

    context "for subscriptions" do
      let(:product) { create(:subscription_product) }
      let(:subscription) { create(:subscription, user:, link: product) }
      let(:purchase_1) do create(:purchase, link: product, email: user.email,
                                            is_original_subscription_purchase: true,
                                            subscription:, created_at: 2.days.ago) end
      let(:post_1) { create(:installment, link: purchase_1.link, published_at: 1.day.ago) }
      let(:subject) { purchase_1.update_json_data_for_mobile }
      before do
        create(:creator_contacting_customers_email_info_sent, purchase: purchase_1, installment: post_1, sent_at: 1.hour.ago)
      end

      it "returns posts for all purchases of the product" do
        subscription_2 = create(:subscription, user: subscription.user, link: product)
        purchase_2 = create(:purchase, link: product, email: subscription_2.user.email,
                                       is_original_subscription_purchase: true,
                                       subscription: subscription_2, created_at: 1.day.ago)
        post_2 = create(:installment, link: purchase_2.link, published_at: 1.hour.ago)
        create(:creator_contacting_customers_email_info_sent, purchase: purchase_2, installment: post_2, sent_at: 2.hours.ago)

        purchase_3 = create(:purchase, link: product, email: subscription_2.user.email,
                                       is_original_subscription_purchase: false,
                                       subscription: subscription_2, created_at: 1.hour.ago)
        post_3 = create(:installment, link: purchase_3.link, published_at: Time.current)
        create(:creator_contacting_customers_email_info_sent, purchase: purchase_3, installment: post_3, sent_at: 1.hour.from_now)

        all_posts = [post_3.external_id, post_1.external_id, post_2.external_id]
        expect(purchase_1.update_json_data_for_mobile.size).to eq(3)
        expect(purchase_1.update_json_data_for_mobile.map { |post| post[:external_id] }).to eq(all_posts)
        expect(purchase_2.update_json_data_for_mobile.size).to eq(3)
        expect(purchase_2.update_json_data_for_mobile.map { |post| post[:external_id] }).to eq(all_posts)
        expect(purchase_3.update_json_data_for_mobile.size).to eq(3)
        expect(purchase_3.update_json_data_for_mobile.map { |post| post[:external_id] }).to eq(all_posts)
      end

      context "when it is deactivated" do
        let(:subscription) { create(:subscription, user:, link: product, deactivated_at: Time.current) }

        context "and access is blocked on cancellation" do
          let(:product) { create(:subscription_product, block_access_after_membership_cancellation: true) }

          it "does not return posts" do
            expect(subject).to be_empty
          end
        end

        context "when access not blocked on cancellation" do
          let(:product) { create(:subscription_product, block_access_after_membership_cancellation: false) }

          it "does return posts" do
            expect(subject).to match_array(a_hash_including(external_id: post_1.external_id))
          end
        end
      end
    end

    context "for products" do
      let(:product) { create(:product, is_licensed: true) }
      let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, price_cents: 100, license: create(:license)) }
      let(:installment) { create(:installment, link: purchase.link, published_at: Time.current) }
      let(:subject) { purchase.update_json_data_for_mobile }

      before do
        create(:creator_contacting_customers_email_info, purchase:, installment:)
      end

      shared_examples "not returns post" do
        it "does not return posts" do
          expect(subject).to be_empty
        end
      end

      shared_examples "returns post" do
        it "does return posts" do
          expect(subject).to match_array(a_hash_including(external_id: installment.external_id))
        end
      end

      context "with a failed purchase" do
        let(:purchase) { create(:failed_purchase, purchaser: user, email: user.email, link: product) }

        include_examples "not returns post"
      end

      context "with fully refunded purchase" do
        let(:purchase) { create(:refunded_purchase, purchaser: user, email: user.email, link: product, price_cents: 100, license: create(:license)) }

        include_examples "not returns post"
      end

      context "with chargedback purchase" do
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, price_cents: 100, license: create(:license), chargeback_date: Time.current) }

        include_examples "not returns post"
      end

      context "with chargedback purchase" do
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, price_cents: 100, license: create(:license), chargeback_date: Time.current) }

        include_examples "not returns post"
      end

      context "with gift sent purchase" do
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, is_gift_sender_purchase: true) }

        include_examples "not returns post"
      end

      context "with chargedback reversed purchase" do
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, price_cents: 100, license: create(:license), chargeback_date: Time.current, chargeback_reversed: true) }

        include_examples "returns post"
      end

      context "with partially refunded purchases" do
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, stripe_partially_refunded: true) }

        include_examples "returns post"
      end

      context "with test purchases" do
        let(:purchase) { create(:test_purchase, purchaser: user, email: user.email, link: product) }

        include_examples "returns post"
      end

      context "with gift received purchase" do
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, is_gift_receiver_purchase: true) }

        include_examples "returns post"
      end
    end

    context "lapsed subscriptions" do
      before do
        @purchase = create(:membership_purchase)
        @purchase.subscription.update!(cancelled_at: 1.day.ago)
        @product = @purchase.link
        post = create(:seller_installment, seller: @product.user,
                                           bought_products: [@product.unique_permalink],
                                           published_at: 1.day.ago)
        create(:creator_contacting_customers_email_info, installment: post, purchase: @purchase)
      end

      it "returns an empty array when user should lose access after cancellation" do
        @product.update!(block_access_after_membership_cancellation: true)
        expect(@purchase.update_json_data_for_mobile).to eq []
      end

      it "returns content when user should not lose access after cancellation" do
        expect(@purchase.update_json_data_for_mobile).not_to be_empty
      end
    end

    context "updated subscriptions" do
      it "returns posts associated with all purchases, including the updated original purchase" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        email = generate(:email)
        old_purchase = create(:membership_purchase, link: product, subscription:, email:, is_archived_original_subscription_purchase: true)
        new_purchase = create(:membership_purchase, link: product, subscription:, email:, purchase_state: "not_charged")
        subscription.reload

        post_1 = create(:installment, link: product, published_at: 1.day.ago)
        create(:creator_contacting_customers_email_info_sent, purchase: new_purchase, installment: post_1, sent_at: 1.hour.ago)
        post_2 = create(:installment, link: product, published_at: 1.day.ago)
        create(:creator_contacting_customers_email_info_sent, purchase: old_purchase, installment: post_2, sent_at: 1.hour.ago)

        expect(old_purchase.update_json_data_for_mobile.map { |post| post[:external_id] }).to match_array [post_1.external_id, post_2.external_id]
        expect(new_purchase.update_json_data_for_mobile.map { |post| post[:external_id] }).to match_array [post_1.external_id, post_2.external_id]
      end
    end

    context "Purchase.preload_product_updates_data!" do
      def capture_queries(&block)
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].present? && !payload[:sql].start_with?("EXPLAIN", "SAVEPOINT", "RELEASE", "ROLLBACK", "BEGIN", "COMMIT") }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
        queries
      end

      it "bounds queries for a bare update_json_data_for_mobile call (mobile url_redirect_attributes path)" do
        # The mobile url_redirect_attributes endpoint calls purchase.update_json_data_for_mobile
        # directly (via UrlRedirect#product_json_data) without an explicit preload pass. That
        # call must route through the batched preloader — the old inline implementation issued
        # one email_infos/url_redirects/product_files SELECT per installment (Sentry N+1 on
        # Api::Mobile::UrlRedirectsController#url_redirect_attributes).
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        purchase = create(:membership_purchase, link: product, subscription:)
        subscription.reload

        5.times do |i|
          post = create(:installment, link: product, published_at: (i + 1).days.ago)
          create(:product_file, installment: post, link: nil)
          create(:url_redirect, installment: post, purchase:)
          create(:creator_contacting_customers_email_info_sent, purchase:, installment: post, sent_at: i.hours.ago)
        end

        fresh = Purchase.find(purchase.id)

        queries = capture_queries do
          fresh.update_json_data_for_mobile
        end

        per_installment_email_info = queries.count { |q| q.include?("email_infos") && q.include?("installment_id") && !q.include?("IN") }
        per_installment_url_redirect = queries.count { |q| q.include?("url_redirects") && q.include?("installment_id") && !q.include?("IN") }

        expect(per_installment_email_info).to eq(0)
        expect(per_installment_url_redirect).to eq(0)
      end

      it "produces output byte-identical to the single-purchase path" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        purchase = create(:membership_purchase, link: product, subscription:)
        subscription.reload

        5.times do |i|
          post = create(:installment, link: product, published_at: (i + 1).days.ago)
          create(:product_file, installment: post, link: nil)
          create(:creator_contacting_customers_email_info_sent, purchase:, installment: post, sent_at: i.hours.ago)
        end

        # Compare results using fresh instances so neither path's caching contaminates the other.
        single_purchase = Purchase.find(purchase.id)
        single_result = single_purchase.update_json_data_for_mobile

        batch_purchase = Purchase.find(purchase.id)
        Purchase.preload_product_updates_data!([batch_purchase])
        batch_result = batch_purchase.update_json_data_for_mobile

        expect(batch_result).to eq(single_result)
      end

      it "issues a bounded number of queries regardless of installment count" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        purchase = create(:membership_purchase, link: product, subscription:)
        subscription.reload

        5.times do |i|
          post = create(:installment, link: product, published_at: (i + 1).days.ago)
          create(:product_file, installment: post, link: nil)
          create(:url_redirect, installment: post, purchase:)
          create(:creator_contacting_customers_email_info_sent, purchase:, installment: post, sent_at: i.hours.ago)
        end

        # Reload to drop AR caches.
        fresh = Purchase.find(purchase.id)

        queries = capture_queries do
          Purchase.preload_product_updates_data!([fresh])
          fresh.update_json_data_for_mobile
        end

        # Per-installment queries are the smoking gun. With 5 installments, an unfixed
        # N+1 would show 5+ per-row `installment_id = ?` (no IN) lookups in each table.
        per_installment_url_redirect = queries.count { |q| q.include?("url_redirects") && q.include?("installment_id") && !q.include?("IN") }
        per_installment_product_file = queries.count { |q| q.include?("product_files") && q.include?("installment_id") && !q.include?("IN") }
        per_installment_email_info = queries.count { |q| q.include?("email_infos") && q.include?("installment_id") && !q.include?("IN") }

        expect(per_installment_url_redirect).to eq(0)
        expect(per_installment_product_file).to eq(0)
        expect(per_installment_email_info).to eq(0)
      end

      it "matches the single-purchase path for subscription renewals (email_info keyed on original_purchase.id)" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        # Live original (not archived) — this is what `subscription.original_purchase` resolves to,
        # so the renewal lookup actually exercises the `original_purchase&.id` key in the batch path.
        original = create(:membership_purchase, link: product, subscription:)
        renewal = create(:recurring_membership_purchase, link: product, subscription:, email: original.email)
        subscription.reload

        post = create(:installment, link: product, published_at: 1.day.ago)
        create(:product_file, installment: post, link: nil)
        # EmailInfo is keyed on the original purchase, not the renewal — the batch path must
        # find it via original_purchase.id. A regression that keys on the renewal's own id
        # would return no email_info for the renewal and diverge from the single-purchase path.
        create(:creator_contacting_customers_email_info_sent, purchase: original, installment: post, sent_at: 1.hour.ago)

        # Sanity-check the setup: the live-original lookup path is actually exercised.
        expect(Purchase.find(renewal.id).subscription.original_purchase).to eq(original)
        expect(Purchase.find(renewal.id).subscription.original_purchase.id).not_to eq(renewal.id)

        single = Purchase.find(renewal.id).update_json_data_for_mobile

        batch_target = Purchase.find(renewal.id)
        Purchase.preload_product_updates_data!([batch_target])
        batch = batch_target.update_json_data_for_mobile

        expect(batch).to eq(single)
        # The renewal must surface the post via the original's email_info — not an empty result.
        expect(batch.map { |p| p[:external_id] }).to include(post.external_id)
      end

      it "uses the renewal's delivery time for the same member in the mobile lists" do
        product = create(:membership_product)
        buyer = create(:user)
        subscription = create(:subscription, link: product, user: buyer)
        signup = create(:membership_purchase, link: product, subscription:, purchaser: buyer, email: buyer.email)
        renewal = create(:recurring_membership_purchase, link: product, subscription:, purchaser: buyer, email: buyer.email, price_cents: 500)
        post = create(:installment, link: product, published_at: 1.day.ago)
        sent_at = 1.hour.ago.change(usec: 0)
        create(:creator_contacting_customers_email_info_sent, purchase: renewal, installment: post, sent_at:)
        create(:creator_contacting_customers_email_info, installment: post, purchase: signup)

        Purchase.preload_product_updates_data!([signup, renewal])
        [signup, renewal].each do |purchase|
          expect(purchase.update_json_data_for_mobile).to include(hash_including(external_id: post.external_id, published_at: sent_at))
        end
      end

      it "keeps both delivery times when a buyer converts a gift to themselves" do
        product = create(:membership_product)
        buyer = create(:user)
        subscription = create(:subscription, link: product, user: buyer)
        gift = create(:gift, link: product, gifter_email: buyer.email, giftee_email: buyer.email)
        signup = create(:purchase, :gift_sender, link: product, subscription:, is_original_subscription_purchase: true,
                                                 purchaser: buyer, email: buyer.email, gift_given: gift)
        receipt = create(:purchase, :gift_receiver, link: product, subscription:, purchaser: buyer, email: buyer.email, gift_received: gift)
        Gift::ConvertToNonGiftService.new(gift: gift.reload, gifter_signed_off: true, giftee_signed_off: true).process!
        renewal = create(:recurring_membership_purchase, link: product, subscription:, purchaser: buyer, email: buyer.email, price_cents: 500)
        post = create(:installment, link: product, published_at: 1.day.ago)
        sent_at = 1.hour.ago.change(usec: 0)
        create(:creator_contacting_customers_email_info_sent, purchase: renewal, installment: post, sent_at:)

        purchases = buyer.purchases.for_mobile_listing.to_a
        expect(purchases.map(&:id)).to match_array([signup.id, receipt.id])
        Purchase.preload_product_updates_data!(purchases)
        purchases.each do |purchase|
          expect(purchase.update_json_data_for_mobile).to include(hash_including(external_id: post.external_id, published_at: sent_at))
        end
      end

      it "picks the lowest-id UrlRedirect when duplicates exist for the same (purchase, installment)" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        purchase = create(:membership_purchase, link: product, subscription:)
        subscription.reload

        post = create(:installment, link: product, published_at: 1.day.ago)
        create(:product_file, installment: post, link: nil)
        # email_info qualifies the post in product_installments lookup
        create(:creator_contacting_customers_email_info_sent, purchase:, installment: post, sent_at: 1.hour.ago)

        first_redirect = create(:url_redirect, installment: post, purchase:)
        second_redirect = create(:url_redirect, installment: post, purchase:)
        expect(first_redirect.id).to be < second_redirect.id

        batch_target = Purchase.find(purchase.id)
        Purchase.preload_product_updates_data!([batch_target])
        batch = batch_target.update_json_data_for_mobile

        single = Purchase.find(purchase.id).update_json_data_for_mobile

        expect(batch).to eq(single)
        expect(batch.first[:url_redirect_external_id]).to eq(first_redirect.external_id)
      end
    end
  end

  describe "#schedule_workflows" do
    before do
      @product = create(:product)
      @workflow = create(:workflow, seller: @product.user, link: @product, created_at: Time.current)
      @installment = create(:installment, link: @product, workflow: @workflow, published_at: Time.current)
      create(:installment_rule, installment: @installment, delayed_delivery_time: 1.day)
      @purchase = create(:purchase, link: @product)
    end

    it "enqueues SendWorkflowInstallmentWorker for the workflow installments" do
      @purchase.schedule_workflows([@workflow])
      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@installment.id, 1, @purchase.id, nil, nil)
    end

    it "schedules matching non-abandoned cart workflow installments" do
      abandoned_cart_workflow = create(:abandoned_cart_workflow, published_at: 1.day.ago, seller_id: @purchase.seller_id, bought_products: [@product.unique_permalink])
      abandoned_cart_workflow_installment = abandoned_cart_workflow.installments.sole
      abandoned_cart_workflow_installment_rule = create(:installment_rule, installment: abandoned_cart_workflow_installment, time_period: "hour", delayed_delivery_time: 24.hours)

      @purchase.schedule_workflows(Workflow.all)

      expect(SendWorkflowInstallmentWorker.jobs.size).to eq(1)
      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@installment.id, @installment.installment_rule.version, @purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(abandoned_cart_workflow_installment.id, abandoned_cart_workflow_installment_rule.version, @purchase.id, nil, nil)
    end
  end

  describe "#schedule_workflows_for_variants" do
    before do
      @product = create(:product)
      vc = create(:variant_category, link: @product)
      @variant1 = create(:variant, variant_category: vc)
      @variant2 = create(:variant, variant_category: vc)

      # product workflow
      @product_workflow = create(:workflow, seller: @product.user, link: @product, created_at: Time.current)
      @product_installment = create(:installment, link: @product, workflow: @product_workflow, published_at: Time.current)
      create(:installment_rule, installment: @product_installment, delayed_delivery_time: 1.day)

      # variant 1 workflow
      @variant1_workflow = create(:variant_workflow, seller: @product.user, link: @product, base_variant: @variant1)
      @variant1_installment = create(:installment, link: @product, workflow: @variant1_workflow, published_at: Time.current)
      create(:installment_rule, installment: @variant1_installment, delayed_delivery_time: 1.day)

      # variant 2 workflow
      @variant2_workflow = create(:variant_workflow, seller: @product.user, link: @product, base_variant: @variant2)
      @variant2_installment = create(:installment, link: @product, workflow: @variant2_workflow, published_at: Time.current)
      create(:installment_rule, installment: @variant2_installment, delayed_delivery_time: 1.day)

      # seller workflow targeting variant 1
      @seller_workflow_variant_1 = create(:seller_workflow, seller: @product.user, bought_variants: [@variant1.external_id])
      @seller_variant_1_installment = create(:installment, link: @product, workflow: @seller_workflow_variant_1, published_at: Time.current)
      create(:installment_rule, installment: @seller_variant_1_installment, delayed_delivery_time: 1.day)

      # seller workflow targeting variant 2
      @seller_workflow_variant_2 = create(:seller_workflow, seller: @product.user, bought_variants: [@variant2.external_id])
      @seller_variant_2_installment = create(:installment, link: @product, workflow: @seller_workflow_variant_2, published_at: Time.current)
      create(:installment_rule, installment: @seller_variant_2_installment, delayed_delivery_time: 1.day)

      # seller workflow targeting both variants
      @seller_workflow_both_variants = create(:seller_workflow, seller: @product.user, bought_variants: [@variant1.external_id, @variant2.external_id])
      @seller_both_variants_installment = create(:installment, link: @product, workflow: @seller_workflow_both_variants, published_at: Time.current)
      create(:installment_rule, installment: @seller_both_variants_installment, delayed_delivery_time: 1.day)

      # seller workflow targeting neither variant
      @seller_workflow_neither_variant = create(:seller_workflow, seller: @product.user, bought_variants: [create(:variant).external_id])
      @seller_neither_variant_installment = create(:installment, link: @product, workflow: @seller_workflow_neither_variant, published_at: Time.current)
      create(:installment_rule, installment: @seller_neither_variant_installment, delayed_delivery_time: 1.day)

      # seller workflow targeting product
      @seller_workflow_product = create(:seller_workflow, seller: @product.user, bought_products: [@product.unique_permalink])
      @seller_product_installment = create(:installment, link: @product, workflow: @seller_workflow_product, published_at: Time.current)
      create(:installment_rule, installment: @seller_product_installment, delayed_delivery_time: 1.day)

      @purchase = create(:purchase, link: @product, variant_attributes: [@variant1])
    end

    it "enqueues SendWorkflowInstallmentWorker for the purchased variant's workflow installments" do
      @purchase.schedule_workflows_for_variants(excluded_variants: [@variant2])

      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@variant1_installment.id, 1, @purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@seller_variant_1_installment.id, 1, @purchase.id, nil, nil)
    end

    it "enqueues SendWorkflowInstallmentWorker for seller workflows targeted at the purchased variant" do
      @purchase.schedule_workflows_for_variants(excluded_variants: [@variant2])

      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@seller_variant_1_installment.id, 1, @purchase.id, nil, nil)
    end

    it "does not enqueue SendWorkflowInstallmentWorker for workflows that should already have been scheduled" do
      @purchase.schedule_workflows_for_variants(excluded_variants: [@variant2])

      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@product_installment.id, 1, @purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@variant2_installment.id, 1, @purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@seller_variant_2_installment.id, 1, @purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@seller_both_variants_installment.id, 1, @purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@seller_product_installment.id, 1, @purchase.id, nil, nil)
    end

    it "does not enqueue SendWorkflowInstallmentWorker for workflows that don't target the variant" do
      @purchase.schedule_workflows_for_variants(excluded_variants: [@variant2])

      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@seller_neither_variant_installment.id, 1, @purchase.id, nil, nil)
    end

    it "does not enqueue SendWorkflowInstallmentWorker if the workflow is deleted" do
      @variant1_workflow.update!(deleted_at: 1.day.ago)
      @purchase.schedule_workflows_for_variants(excluded_variants: [@variant2])

      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(@variant1_installment.id, 1, @purchase.id, nil, nil)
    end

    it "does not enqueue SendWorkflowInstallmentWorker if old variants are the same as the existing ones" do
      @purchase.schedule_workflows_for_variants(excluded_variants: [@variant1])

      expect(SendWorkflowInstallmentWorker.jobs.size).to eq(0)
    end
  end

  describe "#schedule_all_workflows" do
    it "schedules all workflows that apply to the purchase" do
      user = create(:user)
      product = create(:product, user:)
      variant = create(:variant, variant_category: create(:variant_category, link: product))
      other_product = create(:product, user:)

      product_workflow = create(:workflow, seller: user, link: product)
      product_installment = create(:installment, workflow: product_workflow, published_at: Time.current)
      create(:installment_rule, installment: product_installment, delayed_delivery_time: 1.day)

      other_product_workflow = create(:workflow, seller: user, link: other_product)
      other_product_installment = create(:installment, workflow: other_product_workflow, published_at: Time.current)
      create(:installment_rule, installment: other_product_installment, delayed_delivery_time: 1.day)

      seller_product_workflow = create(:seller_workflow, seller: user, bought_products: [product.unique_permalink])
      seller_product_installment = create(:installment, workflow: seller_product_workflow, published_at: Time.current)
      create(:installment_rule, installment: seller_product_installment, delayed_delivery_time: 1.day)

      seller_variant_workflow = create(:seller_workflow, seller: user, bought_products: [product.unique_permalink])
      seller_variant_installment = create(:installment, workflow: seller_variant_workflow, published_at: Time.current)
      create(:installment_rule, installment: seller_variant_installment, delayed_delivery_time: 1.day)

      other_seller_workflow = create(:seller_workflow, seller: user, bought_products: [other_product.unique_permalink])
      other_seller_installment = create(:installment, workflow: other_seller_workflow, published_at: Time.current)
      create(:installment_rule, installment: other_seller_installment, delayed_delivery_time: 1.day)

      audience_workflow = create(:audience_workflow, seller: user)
      audience_installment = create(:installment, workflow: audience_workflow, published_at: Time.current)
      create(:installment_rule, installment: audience_installment, delayed_delivery_time: 1.day)

      allow(ScheduleWorkflowEmailsWorker).to receive(:perform_in) # bypass :on_create call to #schedule_all_workflows

      purchase = create(:purchase, link: product, variant_attributes: [variant])

      purchase.schedule_all_workflows

      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(product_installment.id, 1, purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(seller_product_installment.id, 1, purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(seller_variant_installment.id, 1, purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(audience_installment.id, 1, purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(other_product_installment.id, 1, purchase.id, nil, nil)
      expect(SendWorkflowInstallmentWorker).not_to have_enqueued_sidekiq_job(other_seller_installment.id, 1, purchase.id, nil, nil)
    end
  end

  describe "#reschedule_workflow_installments" do
    before do
      product = create(:product)
      workflow = create(:workflow, seller: product.user, link: product)

      @past_installment_1 = create(:installment, link: product, workflow:, published_at: Time.current)
      create(:installment_rule, installment: @past_installment_1, delayed_delivery_time: 1.day)

      @past_installment_2 = create(:installment, link: product, workflow:, published_at: Time.current)
      create(:installment_rule, installment: @past_installment_2, delayed_delivery_time: 3.days)

      @future_installment = create(:installment, link: product, workflow:, published_at: Time.current)
      create(:installment_rule, installment: @future_installment, delayed_delivery_time: 5.days)

      @purchase = create(:purchase, link: product, created_at: 4.days.ago)
    end

    context "when it is a quick unsubscribe and resubscribe in less than a minute" do
      it "does not reschedule any workflow installments" do
        unsubscribed_interval = 30.seconds

        travel_to(@purchase.created_at + unsubscribed_interval) do
          expect_any_instance_of(Purchase).to_not receive(:all_workflows)

          @purchase.reschedule_workflow_installments(send_delay: unsubscribed_interval)

          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(@past_installment_1.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(@past_installment_2.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(@future_installment.id, 1, @purchase.id, nil)
        end
      end
    end

    context "when resubscribed after 1 hour and did not miss any workflow installments" do
      it "does not reschedule the workflow installments" do
        unsubscribed_interval = 1.hour

        travel_to(@purchase.created_at + unsubscribed_interval) do
          expect_any_instance_of(Purchase).to receive(:all_workflows).and_call_original

          @purchase.reschedule_workflow_installments(send_delay: unsubscribed_interval)

          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(@past_installment_1.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(@past_installment_2.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(@future_installment.id, 1, @purchase.id, nil)
        end
      end
    end

    context "when resubscribed after 4 days and missed workflow installments" do
      it "reschedules all non-abandoned cart workflow installments in the future" do
        unsubscribed_interval = 4.days

        abandoned_cart_workflow = create(:abandoned_cart_workflow, published_at: Time.current, seller_id: @purchase.seller_id, bought_products: [@purchase.link.unique_permalink])
        abandoned_cart_workflow_installment = abandoned_cart_workflow.installments.sole
        abandoned_cart_workflow_installment_rule = create(:installment_rule, installment: abandoned_cart_workflow_installment, time_period: "hour", delayed_delivery_time: 24.hours)

        travel_to(@purchase.created_at + unsubscribed_interval) do
          expect_any_instance_of(Purchase).to receive(:all_workflows).and_call_original

          @purchase.reschedule_workflow_installments(send_delay: unsubscribed_interval)

          expect(SendWorkflowInstallmentWorker.jobs.size).to eq(3)
          expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@past_installment_1.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@past_installment_2.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@future_installment.id, 1, @purchase.id, nil)
          expect(SendWorkflowInstallmentWorker).to_not have_enqueued_sidekiq_job(abandoned_cart_workflow_installment.id, abandoned_cart_workflow_installment_rule.version, @purchase.id, nil)
        end
      end

      it "does not reschedule member-cancellation workflow installments" do
        unsubscribed_interval = 4.days

        cancellation_workflow = create(:workflow, seller: @purchase.seller, link: @purchase.link,
                                                  workflow_trigger: Workflow::MEMBER_CANCELLATION_WORKFLOW_TRIGGER,
                                                  published_at: Time.current)
        cancellation_installment = create(:installment, link: @purchase.link, workflow: cancellation_workflow, published_at: Time.current)
        create(:installment_rule, installment: cancellation_installment, delayed_delivery_time: 2.days)

        travel_to(@purchase.created_at + unsubscribed_interval) do
          @purchase.reschedule_workflow_installments(send_delay: unsubscribed_interval)

          expect(SendWorkflowInstallmentWorker.jobs.size).to eq(3)
          enqueued_installment_ids = SendWorkflowInstallmentWorker.jobs.map { _1["args"].first }
          expect(enqueued_installment_ids).to match_array([@past_installment_1.id, @past_installment_2.id, @future_installment.id])
          expect(enqueued_installment_ids).to_not include(cancellation_installment.id)
        end
      end

      it "does not reschedule opened-no-click workflow installments" do
        unsubscribed_interval = 4.days

        watched_post = create(:published_installment, seller: @purchase.seller, link: @purchase.link)
        opened_no_click_workflow = create(:workflow, seller: @purchase.seller, link: @purchase.link,
                                                     workflow_trigger: Workflow::OPENED_NO_CLICK_WORKFLOW_TRIGGER,
                                                     workflow_trigger_post_id: watched_post.external_id, published_at: Time.current)
        opened_no_click_installment = create(:installment, link: @purchase.link, workflow: opened_no_click_workflow, published_at: Time.current)
        create(:installment_rule, installment: opened_no_click_installment, delayed_delivery_time: 2.days)

        travel_to(@purchase.created_at + unsubscribed_interval) do
          @purchase.reschedule_workflow_installments(send_delay: unsubscribed_interval)

          enqueued_installment_ids = SendWorkflowInstallmentWorker.jobs.map { _1["args"].first }
          expect(enqueued_installment_ids).to match_array([@past_installment_1.id, @past_installment_2.id, @future_installment.id])
        end
      end
    end
  end
end
