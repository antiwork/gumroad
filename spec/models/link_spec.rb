# frozen_string_literal: true

require "spec_helper"

describe Link do
  describe "#publish! with an apply-to-all affiliate" do
    it "creates the assignment through ProductAffiliate" do
      seller = create(:user)
      affiliate = create(:direct_affiliate, seller:, apply_to_all_products: true)
      product = create(:product, user: seller, draft: true)
      expect(ProductAffiliate).to receive(:create_if_missing!).with(affiliate:, product:).and_call_original

      expect do
        product.publish!
      end.to have_enqueued_mail(AffiliateMailer, :notify_direct_affiliate_of_new_product).with(affiliate.id, product.id)

      expect(affiliate.product_affiliates.find_by(link_id: product.id)).to be_present
    end

    it "adds apply-to-all affiliates to a collab product" do
      seller = create(:user)
      affiliate = create(:direct_affiliate, seller:, apply_to_all_products: true)
      product = create(:product, user: seller, draft: true, is_collab: true)

      product.publish!

      expect(product.reload).to be_published
      expect(affiliate.product_affiliates.find_by(link_id: product.id)).to be_present
    end

    it "preserves concurrent changes to other flags" do
      seller = create(:user)
      product = create(:product, user: seller, draft: true, display_product_reviews: false)
      allow(product).to receive(:auto_transcode_videos?).and_return(false)
      Link.find(product.id).update_flag!(:display_product_reviews, true, true)

      product.publish!

      expect(product.reload).to be_display_product_reviews
      expect(product).to be_transcode_videos_on_purchase
    end

    it "merges the caller's flag changes into the current flags" do
      seller = create(:user)
      product = create(:product, user: seller, draft: true, display_product_reviews: false, should_show_sales_count: false)
      allow(product).to receive(:auto_transcode_videos?).and_return(false)
      product.display_product_reviews = true
      Link.find(product.id).update_flag!(:should_show_sales_count, true, true)

      product.publish!

      expect(product.reload).to be_display_product_reviews
      expect(product).to be_should_show_sales_count
    end


    it "lets an assignment deadlock roll back the caller transaction" do
      seller = create(:user)
      affiliates = create_list(:direct_affiliate, 2, seller:, apply_to_all_products: true)
      product = create(:product, user: seller, draft: true)
      assignment_count = 0
      allow(ProductAffiliate).to receive(:create_if_missing!).and_wrap_original do |method, **attributes|
        assignment_count += 1
        raise ActiveRecord::Deadlocked if assignment_count == 2

        method.call(**attributes)
      end
      expect(AffiliateMailer).not_to receive(:notify_direct_affiliate_of_new_product)

      expect do
        ActiveRecord::Base.transaction { product.publish! }
      end.to raise_error(ActiveRecord::Deadlocked)

      expect(product.reload).not_to be_published
      expect(ProductAffiliate.where(affiliate: affiliates, product:)).to be_empty
      expect(assignment_count).to eq(2)
    end
  end

  describe "custom_failed_payment_text validation" do
    let(:product) { build(:product) }

    it "accepts plain text" do
      product.custom_failed_payment_text = "Your card was declined. Reply to this email if you need help."
      expect(product).to be_valid
    end

    ["see https://evil.example/pay", "go to www.evil.example", "pay at evil.com", "pay at billing-check.xyz", "visit pay.example.dev", "<b>hi</b>"].each do |text|
      it "rejects #{text.inspect}" do
        product.custom_failed_payment_text = text
        expect(product).not_to be_valid
        expect(product.errors.full_messages.join).to include "Failed payment message"
      end
    end

    it "accepts sentences and decimals that are not domains" do
      product.custom_failed_payment_text = "Card declined. Please retry, e.g. with another card. Fee is 3.50 USD."
      expect(product).to be_valid
    end

    it "rejects text over the limit" do
      product.custom_failed_payment_text = "a" * 501
      expect(product).not_to be_valid
    end
  end

  describe "default offer code validation" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 2000) }

    it "allows a discount code that applies to the product" do
      offer_code = create(:offer_code, user: seller, products: [product])

      expect(product.update(default_offer_code_id: offer_code.id)).to eq(true)
      expect(product.reload.default_offer_code_id).to eq(offer_code.id)
    end

    it "disallows an upsell's codeless discount" do
      upsell = create(:upsell, seller:, product:)
      upsell.build_offer_code(user: seller, products: [product], amount_percentage: 10, amount_cents: nil)
      upsell.save!

      expect(product.update(default_offer_code_id: upsell.offer_code.id)).to eq(false)
      expect(product.errors.full_messages).to include("Default offer code must belong to your offer codes")
      expect(product.reload.default_offer_code_id).to be_nil
    end

    it "disallows a discount limited to new customers" do
      offer_code = create(:offer_code, :for_new_customers, user: seller, products: [product])

      expect(product.update(default_offer_code_id: offer_code.id)).to eq(false)
      expect(product.errors.full_messages).to include("Default offer code cannot be limited to new customers")
      expect(product.reload.default_offer_code_id).to be_nil
    end
  end

  describe "#effective_default_offer_code" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 1000) }
    let(:own) { seller.offer_codes.create!(code: "OWN50", amount_percentage: 50, products: [product]) }
    let(:auto_code) { seller.offer_codes.create!(code: "SHOP20", amount_percentage: 20, universal: true, products: [], auto_apply: true) }

    before do
      product.update!(default_offer_code: own)
      Current.reset
    end

    it "keeps a redeemable explicit default over the auto-applied code" do
      auto_code

      expect(product.reload.effective_default_offer_code).to eq(own)
      expect(product.discounted_price_cents(1000)).to eq(500)
    end

    it "falls back to the auto-applied code once the explicit default has expired" do
      auto_code
      own.update!(valid_at: 2.days.ago, expires_at: 1.day.ago)

      expect(product.reload.effective_default_offer_code).to eq(auto_code)
      expect(product.discounted_price_cents(1000)).to eq(800)
      expect(BestOfferCodeService.new(product:).result).to include(valid: true, code: "SHOP20")
    end

    it "prices an existing-customers-only default's product with the auto-applied code" do
      auto_code
      own.update!(existing_customers_only: true, ownership_products: [product])

      expect(product.reload.effective_default_offer_code).to eq(auto_code)
      expect(product.discounted_price_cents(1000)).to eq(800)
    end

    it "falls back to the auto-applied code before the explicit default starts" do
      auto_code
      own.update!(valid_at: 1.day.from_now)

      expect(product.reload.effective_default_offer_code).to eq(auto_code)
    end

    it "falls back to the auto-applied code once the explicit default is deleted" do
      auto_code
      own.update_column(:deleted_at, Time.current)

      expect(product.reload.effective_default_offer_code).to eq(auto_code)
    end

    it "falls back to the auto-applied code once the explicit default's use cap is spent" do
      auto_code
      own.update!(max_purchase_count: 1)
      create(:purchase, link: product, offer_code: own, seller:)

      expect(product.reload.effective_default_offer_code).to eq(auto_code)
      expect(product.discounted_price_cents(1000)).to eq(800)
      expect(BestOfferCodeService.new(product:).result).to include(valid: true, code: "SHOP20")
    end

    it "returns a lapsed explicit default unchanged when the seller has no auto-applied code" do
      own.update!(valid_at: 2.days.ago, expires_at: 1.day.ago)

      expect(product.reload.effective_default_offer_code).to eq(own)
      expect(product.discounted_price_cents(1000)).to eq(1000)
    end

    context "when checkout refuses the explicit default" do
      it "falls back to the auto-applied code when the explicit default has no code" do
        auto_code
        own.update_column(:code, nil)

        expect(product.reload.effective_default_offer_code).to eq(auto_code)
      end

      it "falls back to the auto-applied code when a fixed-amount default no longer matches the product's currency" do
        auto_code
        own.update!(amount_percentage: nil, amount_cents: 300, currency_type: "usd")
        product.update!(price_currency_type: "eur", price_range: "10")

        expect(product.reload.effective_default_offer_code).to eq(auto_code)
        expect(product.discounted_price_cents(1000)).to eq(800)
      end

      it "returns the explicit default unchanged when the seller has no auto-applied code" do
        own.update_column(:code, nil)

        expect(product.reload.effective_default_offer_code).to eq(own)
      end
    end
  end

  describe "repairing detached defaults after concurrent edits" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 2000) }
    let(:other_product) { create(:product, user: seller, price_cents: 1000) }

    it "clears a default whose code was detached before the assignment committed" do
      offer_code = create(:offer_code, user: seller, products: [product, other_product])
      offer_code.products.delete(product)
      # The assignment's validation read the join table before the concurrent
      # edit landed; skip it to reproduce that stale read.
      allow_any_instance_of(Link).to receive(:default_offer_code_must_be_valid)

      product.update!(default_offer_code_id: offer_code.id)

      expect(product.reload.default_offer_code_id).to be_nil
    end

    it "repairs even when a later save in the same transaction overwrites saved_changes" do
      offer_code = create(:offer_code, user: seller, products: [product, other_product])
      offer_code.products.delete(product)
      allow_any_instance_of(Link).to receive(:default_offer_code_must_be_valid)

      Link.transaction do
        product.update!(default_offer_code_id: offer_code.id)
        product.update!(name: "Renamed")
      end

      expect(product.reload.default_offer_code_id).to be_nil
    end

    it "leaves the default alone when the code is reattached before the clearing write" do
      offer_code = create(:offer_code, user: seller, products: [product, other_product])
      offer_code.products.delete(product)
      allow_any_instance_of(Link).to receive(:default_offer_code_must_be_valid)
      product.update_column(:default_offer_code_id, offer_code.id)

      # Stand in for a concurrent request re-adding the product after this repair
      # decided the default was detached but before its UPDATE lands.
      allow(Link).to receive(:where).and_wrap_original do |original, *args|
        offer_code.products << product unless offer_code.products.reload.include?(product)
        original.call(*args)
      end

      product.send(:repair_detached_default_offer_code)

      expect(product.reload.default_offer_code_id).to eq(offer_code.id)
    end
  end

  describe "clearing detached default discounts on undelete" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, price_cents: 2000) }

    it "clears a default discount that detached while the product was deleted" do
      offer_code = create(:offer_code, user: seller, products: [product])
      product.update!(default_offer_code_id: offer_code.id)
      product.update!(deleted_at: Time.current)
      offer_code.products.delete(product)

      product.update!(deleted_at: nil)

      expect(product.reload.default_offer_code_id).to be_nil
    end

    it "keeps a default discount that still applies" do
      offer_code = create(:offer_code, user: seller, products: [product])
      product.update!(default_offer_code_id: offer_code.id)
      product.update!(deleted_at: Time.current)

      product.update!(deleted_at: nil)

      expect(product.reload.default_offer_code_id).to eq(offer_code.id)
    end

    it "keeps a valid default another request assigned while this undelete was in flight" do
      detached = create(:offer_code, user: seller, products: [product])
      product.update!(default_offer_code_id: detached.id)
      product.update!(deleted_at: Time.current)
      detached.products.delete(product)
      replacement = create(:offer_code, user: seller, products: [product], amount_cents: 300)

      # Stand in for a concurrent request assigning a valid default after this
      # save decided the old one was detached but before the clearing write lands.
      # Injected at the UPDATE itself, so a repair that reads through the scope and
      # then writes blindly is still caught.
      allow_any_instance_of(ActiveRecord::Relation).to receive(:update_all).and_wrap_original do |original, *args|
        Link.connection.update(
          Link.sanitize_sql(["UPDATE links SET default_offer_code_id = ? WHERE id = ?", replacement.id, product.id])
        )
        original.call(*args)
      end

      product.update!(deleted_at: nil)

      expect(product.reload.default_offer_code_id).to eq(replacement.id)
    end

    it "leaves the in-memory product agreeing with the cleared row" do
      offer_code = create(:offer_code, user: seller, products: [product])
      product.update!(default_offer_code_id: offer_code.id)
      product.update!(deleted_at: Time.current)
      offer_code.products.delete(product)

      product.update!(deleted_at: nil)

      expect(product.default_offer_code_id).to be_nil
      expect(product.default_offer_code).to be_nil
      expect(product.changed?).to eq(false)
    end
  end

  describe "custom permalink uniqueness" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller) }

    it "lets a product take the unique permalink of the seller's deleted product" do
      deleted = create(:product, user: seller, deleted_at: Time.current)

      product.custom_permalink = deleted.unique_permalink

      expect(product).to be_valid
      expect(product.save).to eq(true)
    end

    it "lets an already deleted product be deleted again when an alive sibling now holds its custom permalink" do
      deleted = create(:product, user: seller, deleted_at: 1.day.ago, custom_permalink: "reusedslug")
      create(:product, user: seller, unique_permalink: "reusedslug")

      expect { deleted.delete! }.not_to raise_error
      expect(deleted.reload).to be_deleted
    end

    it "rejects the unique permalink of another alive product of the seller" do
      other = create(:product, user: seller)

      product.custom_permalink = other.unique_permalink

      expect(product).not_to be_valid
      expect(product.errors[:custom_permalink]).to eq(["is already used by another one of your products"])
    end

    it "rejects the unique permalink of an unpublished product, which still resolves" do
      unpublished = create(:product, user: seller, purchase_disabled_at: Time.current)

      product.custom_permalink = unpublished.unique_permalink

      expect(product).not_to be_valid
      expect(product.errors[:custom_permalink]).to eq(["is already used by another one of your products"])
    end

    it "rejects the unique permalink of another alive product on a new product" do
      other = create(:product, user: seller)

      new_product = build(:product, user: seller, custom_permalink: other.unique_permalink)

      expect(new_product).not_to be_valid
      expect(new_product.errors[:custom_permalink]).to eq(["is already used by another one of your products"])
    end

    it "does not affect another seller's products" do
      other_seller_product = create(:product, user: create(:user))

      product.custom_permalink = other_seller_product.unique_permalink

      expect(product).to be_valid
    end

    it "serves the live product on the reused slug and refuses to restore the deleted one" do
      deleted = create(:product, user: seller, deleted_at: Time.current)
      product.update!(custom_permalink: deleted.unique_permalink)

      expect(Link.fetch_leniently(deleted.unique_permalink, user: seller)).to eq(product)

      expect(deleted.update(deleted_at: nil)).to eq(false)
      expect(deleted.errors[:base]).to eq(["Can't restore this product: another one of your products already uses its URL as a custom permalink"])
      expect(deleted.reload).to be_deleted
      expect(Link.fetch_leniently(deleted.unique_permalink, user: seller)).to eq(product)
    end

    it "refuses to restore a deleted product whose URL an unpublished product uses" do
      deleted = create(:product, user: seller, deleted_at: Time.current)
      product.update!(custom_permalink: deleted.unique_permalink)
      product.unpublish!

      expect(deleted.update(deleted_at: nil)).to eq(false)
      expect(deleted.reload).to be_deleted
    end

    it "restores a deleted product once nothing else uses its unique permalink" do
      deleted = create(:product, user: seller, deleted_at: Time.current)
      product.update!(custom_permalink: deleted.unique_permalink)
      product.update!(custom_permalink: "renamed")

      expect(deleted.update(deleted_at: nil)).to eq(true)
      expect(Link.fetch_leniently(deleted.unique_permalink, user: seller)).to eq(deleted)
    end

    it "locks the seller before the profile row when a save that claims a permalink shows the product in sections" do
      seller.seller_profile.save!
      product.custom_permalink = "claimed-slug"
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql].to_s }

      begin
        ActiveRecord::Base.transaction { product.show_in_sections!([]) }
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      seller_lock = statements.index { _1.include?("FROM `users`") && _1.include?("FOR UPDATE") }
      profile_lock = statements.index { _1.include?("FROM `seller_profiles`") && _1.include?("FOR UPDATE") }
      expect(seller_lock).to be_present
      expect(profile_lock).to be_present
      expect(seller_lock).to be < profile_lock
    end

    it "fails the lock when a stale copy repeats a permalink that has since changed in storage" do
      product.update!(custom_permalink: "first-slug")
      stale = Link.find(product.id)
      Link.where(id: product.id).update_all(custom_permalink: "second-slug")

      expect { Link.transaction { stale.lock_for_permalink_claim!("first-slug") } }.to raise_error(Link::PermalinkChangedDuringLock)
    end

    it "takes no plain read before the locks, so the transaction snapshot is not pinned early" do
      product.update!(custom_permalink: "first-slug")
      loaded = Link.find(product.id)
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql].to_s }

      begin
        Link.transaction { loaded.lock_for_permalink_claim!("new-slug") }
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      queries = statements.grep(/\ASELECT/)
      expect(queries.first).to include("FROM `users`").and include("FOR UPDATE")
    end

    it "fails the lock rather than take the seller row after the product row when the permalink moves during the lock" do
      product.update!(custom_permalink: "first-slug")
      stale = Link.find(product.id)
      allow(stale).to receive(:lock!).and_wrap_original do |original, *args|
        Link.where(id: product.id).update_all(custom_permalink: "second-slug")
        original.call(*args)
      end

      expect { Link.transaction { stale.lock_for_permalink_claim!("first-slug") } }.to raise_error(Link::PermalinkChangedDuringLock)
    end

    it "keeps the permalink checks' locking reads on the seller's own rows" do
      deleted = create(:product, user: seller, deleted_at: Time.current)
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql].to_s }

      begin
        product.update!(custom_permalink: "claimed-slug")
        Link.find(deleted.id).update!(deleted_at: nil)
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      permalink_reads = statements.select { _1.include?("FROM `links`") && _1.include?("FOR UPDATE") && _1.include?("permalink` =") }
      expect(permalink_reads.size).to be >= 3
      expect(permalink_reads).to all(include("INDEX(links index_links_on_user_id)"))
    end

    it "locks the seller before the product row when publishing restores a deleted product" do
      deleted = create(:product, user: seller, deleted_at: Time.current)
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql].to_s }

      begin
        Link.find(deleted.id).publish!
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      seller_lock = statements.index { _1.include?("FROM `users`") && _1.include?("FOR UPDATE") }
      product_lock = statements.index { _1.include?("FROM `links`") && _1.include?("FOR UPDATE") }
      expect(seller_lock).to be_present
      expect(product_lock).to be_present
      expect(seller_lock).to be < product_lock
      expect(deleted.reload).not_to be_deleted
    end

    it "restores a deleted product that has no conflict" do
      deleted = create(:product, user: seller, deleted_at: Time.current)

      expect(deleted.update(deleted_at: nil)).to eq(true)
    end
  end

  describe "#plaintext_description" do
    def description_for(html)
      create(:product, description: html).plaintext_description
    end

    # Block elements carry no whitespace of their own, so stripping the tags used to fuse
    # "</h2><p>" into "What you getA 25-page guide" in every meta/OG/feed description.
    it "separates a heading from the paragraph after it" do
      expect(description_for("<h2>What you get</h2><p>A 25-page guide</p>"))
        .to eq("What you get A 25-page guide")
    end

    it "separates list items" do
      expect(description_for("<ul><li>One</li><li>Two</li></ul>")).to eq("One Two")
    end

    it "decodes entities so callers get real text rather than escaped text" do
      expect(description_for("<p>Fish &amp; Chips &mdash; 100% caf&eacute;</p>"))
        .to eq("Fish & Chips — 100% café")
    end

    it "collapses the separators it inserts around inline markup" do
      expect(description_for("<p>A <strong>bold</strong> word</p>")).to eq("A bold word")
    end

    it "returns an empty string when there is no description" do
      expect(description_for(nil)).to eq("")
      expect(description_for("   ")).to eq("")
    end

    it "returns an empty string for a markup-only description" do
      expect(description_for("<p><br></p>")).to eq("")
    end
  end

  describe "#recurrences renewal_reminder_days" do
    let(:product) { create(:membership_product) }

    it "lists reminder lead times when the seller has renewal reminders" do
      Feature.activate_user(:membership_renewal_reminders, product.user)

      expect(product.recurrences[:enabled].map { _1[:renewal_reminder_days] }.flatten).not_to be_empty
    end

    it "lists none when renewal reminders are off for the seller" do
      Feature.deactivate_user(:membership_renewal_reminders, product.user)

      expect(product.recurrences[:enabled].map { _1[:renewal_reminder_days] }).to all(eq([]))
    end

    it "gives the trial-ending lead time for a free-trial product" do
      Feature.activate_user(:membership_renewal_reminders, product.user)
      product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)

      expect(product.recurrences[:free_trial_reminder_days]).to eq(2)
    end

    it "gives no trial-ending lead time without a free trial or with renewal reminders off" do
      Feature.activate_user(:membership_renewal_reminders, product.user)
      expect(product.recurrences[:free_trial_reminder_days]).to be_nil

      product.update!(free_trial_enabled: true, free_trial_duration_amount: 1, free_trial_duration_unit: :week)
      Feature.deactivate_user(:membership_renewal_reminders, product.user)
      expect(product.recurrences[:free_trial_reminder_days]).to be_nil
    end
  end

  describe "#accepts_waitlist_signups?" do
    let(:product) { create(:product, waitlist_enabled: true, purchase_disabled_at: Time.current) }

    it "is true for an unpublished product with the waitlist on" do
      expect(product.accepts_waitlist_signups?).to be(true)
    end

    it "is true for a draft" do
      product.update!(purchase_disabled_at: nil, draft: true)

      expect(product.accepts_waitlist_signups?).to be(true)
    end

    it "is false with the waitlist off" do
      product.update!(waitlist_enabled: false)

      expect(product.accepts_waitlist_signups?).to be(false)
    end

    it "is false for a product that still has the retired Iffy moderation flag" do
      product = create(:product, DEPRECATED_moderated_by_iffy: true, purchase_disabled_at: Time.current)

      expect(product.accepts_waitlist_signups?).to be(false)
    end

    it "is false once the product is published" do
      product.update!(purchase_disabled_at: nil)

      expect(product.accepts_waitlist_signups?).to be(false)
    end

    it "is false for a product that staff unpublished, banned, or deleted" do
      expect(create(:product, waitlist_enabled: true, purchase_disabled_at: Time.current, is_unpublished_by_admin: true).accepts_waitlist_signups?).to be(false)
      expect(create(:product, waitlist_enabled: true, purchase_disabled_at: Time.current, banned_at: Time.current).accepts_waitlist_signups?).to be(false)
      expect(create(:product, waitlist_enabled: true, purchase_disabled_at: Time.current, deleted_at: Time.current).accepts_waitlist_signups?).to be(false)
    end
  end

  describe "#html_safe_description" do
    let(:product) { create(:product) }

    def scrubbed_description(html)
      product.description = html
      product.html_safe_description
    end

    it "keeps an image gallery with the link on each image" do
      gallery = '<div class="image-gallery">' \
        '<figure><a href="https://example.com/one" target="_blank" rel="noopener noreferrer nofollow"><img src="https://example.com/1.png"></a><p class="figcaption"></p></figure>' \
        '<figure><img src="https://example.com/2.png"><p class="figcaption">Second</p></figure>' \
        "</div>"

      expect(scrubbed_description(gallery).delete("\n")).to eq(gallery)
    end

    it "keeps a Heyzine shelf frame" do
      frame = %(<iframe src="https://heyzine.com/shelf/66f3c4fc1e.html" style="width: 100%; height: 800px;" allowfullscreen></iframe>)

      expect(scrubbed_description(frame)).to include(%(src="https://heyzine.com/shelf/66f3c4fc1e.html"))
    end

    it "keeps a Heyzine shelf frame at its named address too" do
      frame = %(<iframe src="https://heyzine.com/shelf/turningtopeacelibrary" style="width: 100%; height: 800px;" allowfullscreen></iframe>)

      expect(scrubbed_description(frame)).to include(%(src="https://heyzine.com/shelf/turningtopeacelibrary"))
    end

    it "keeps a Heyzine flip book frame" do
      expect(scrubbed_description(%(<iframe src="https://heyzine.com/flip-book/66f3c4fc1e.html"></iframe>))).to include(%(src="https://heyzine.com/flip-book/66f3c4fc1e.html"))
    end

    it "drops a Heyzine page that is not a flip book or a shelf" do
      expect(scrubbed_description(%(<iframe src="https://heyzine.com/account/66f3c4fc1e.html"></iframe>))).not_to include("<iframe")
    end

    it "drops anything but the exact shelf URL" do
      [
        %(<iframe src="https://heyzine.com.evil.test/shelf/66f3c4fc1e.html"></iframe>),
        %(<iframe src="https://www.heyzine.com/shelf/66f3c4fc1e.html"></iframe>),
        %(<iframe src="http://heyzine.com/shelf/66f3c4fc1e.html"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/66f3c4fc1e.html.evil"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/turningtopeacelibrary.html.evil"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/turningtopeacelibrary/2"></iframe>),
        %(<iframe src="https://www.heyzine.com/shelf/turningtopeacelibrary"></iframe>),
        %(<iframe src="http://heyzine.com/shelf/turningtopeacelibrary"></iframe>),
        %(<iframe src="https://heyzine.com:8443/shelf/turningtopeacelibrary"></iframe>),
        %(<iframe src="https://evil.test@heyzine.com/shelf/turningtopeacelibrary"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/turningtopeacelibrary?x=1"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/turningtopeacelibrary#f"></iframe>),
        %(<iframe src="https://heyzine.com:8443/shelf/66f3c4fc1e.html"></iframe>),
        %(<iframe src="https://heyzine.com:443/shelf/66f3c4fc1e.html"></iframe>),
        %(<iframe src="https://evil.test@heyzine.com/shelf/66f3c4fc1e.html"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/66f3c4fc1e.html?x=1"></iframe>),
        %(<iframe src="https://heyzine.com/shelf/66f3c4fc1e.html#f"></iframe>),
        %(<iframe src="HTTPS://heyzine.com/shelf/66f3c4fc1e.html"></iframe>),
      ].each do |frame|
        expect(scrubbed_description(frame)).not_to include("<iframe"), frame
      end
    end
  end

  describe "#html_safe_description" do
    let(:product) { create(:product, description: "<p>Original body</p>") }

    it "parses once per description value and reparses after the description changes" do
      expect(product).to receive(:sanitize).once.and_call_original
      2.times { product.html_safe_description }

      expect(product).to receive(:sanitize).once.and_call_original
      product.description = "<p>Changed body</p>"
      expect(product.html_safe_description).to include("Changed body")
    end
  end

  describe "#purchase_info_for_product_page" do
    let(:product) { create(:product) }
    let(:buyer) { create(:buyer_user) }

    context "when the buyer's chargeback was won" do
      # A won dispute keeps chargeback_date and sets chargeback_reversed, and the buyer keeps
      # access (Purchase.not_chargedback_or_chargedback_reversed), so the page must not read
      # as not bought.
      before do
        create(:purchase, link: product, purchaser: buyer, chargeback_date: 1.month.ago, chargeback_reversed: true)
      end

      it "still reports the purchase" do
        expect(product.purchase_info_for_product_page(buyer, nil)).to be_present
      end
    end

    context "when the buyer's chargeback stands" do
      before do
        create(:purchase, link: product, purchaser: buyer, chargeback_date: 1.month.ago)
      end

      it "reports no purchase" do
        expect(product.purchase_info_for_product_page(buyer, nil)).to be_nil
      end
    end
  end

  describe "#cart_item rent param" do
    let(:product) { create(:product, purchase_type: "buy_and_rent", rental_price_cents: 99) }

    it "reads the string rent=false as not a rental" do
      expect(product.cart_item(rent: "false")[:rental]).to eq(false)
    end

    it "reads the string rent=true as a rental" do
      expect(product.cart_item(rent: "true")[:rental]).to eq(true)
    end

    it "is not a rental when rent is missing" do
      expect(product.cart_item({})[:rental]).to eq(false)
    end

    it "is a rental whatever the link says when the product can only be rented" do
      product.update!(purchase_type: "rent_only")

      [{}, { rent: "false" }, { rent: "true" }].each do |params|
        expect(product.cart_item(params)).to include(rental: true, price: 99)
      end
    end

    it "is not a rental when the product has no rental price" do
      product.prices.alive.is_rental.each(&:mark_deleted!)

      expect(product.reload.cart_item(rent: "true")).to include(rental: false, price: product.price_cents)
    end

    it "is not a rental when the product can only be bought" do
      product.update_column(:purchase_type, "buy_only")

      expect(product.prices.alive.is_rental).to be_present
      expect(product.reload.cart_item(rent: "true")).to include(rental: false, price: product.price_cents)
    end
  end

  describe "#cart_item choices that a link can switch off" do
    it "reads force_new_subscription as true or false" do
      membership = create(:membership_product)

      chosen = ["true", "false", nil].map { membership.cart_item(force_new_subscription: _1)[:force_new_subscription] }
      expect(chosen).to eq([true, false, false])
    end

    it "reads pay_in_installments as true or false" do
      product = create(:product, :with_installment_plan, user: create(:user, :eligible_for_service_products), price_cents: 30_00)

      chosen = ["true", "false", nil].map { product.cart_item(pay_in_installments: _1)[:pay_in_installments] }
      expect(chosen).to eq([true, false, false])
    end
  end

  describe "membership length choice" do
    let(:product) { create(:membership_product, duration_in_months: 6, membership_length_choice_enabled: true) }

    before { Feature.activate_user(:membership_length_choice, product.user) }

    it "is offered only on a fixed-length membership whose seller turned it on, while the feature is on" do
      expect(product.offers_membership_length_choice?).to be(true)
      expect(product.membership_length_choice_props).to eq(membership_length_choice: { renews_by_default: false })

      Feature.deactivate_user(:membership_length_choice, product.user)
      expect(product.offers_membership_length_choice?).to be(false)
      expect(product.membership_length_choice_props).to eq({})
      Feature.activate_user(:membership_length_choice, product.user)

      product.duration_in_months = nil
      expect(product.offers_membership_length_choice?).to be(false)

      product.duration_in_months = 6
      product.membership_length_choice_enabled = false
      expect(product.offers_membership_length_choice?).to be(false)
    end

    it "preselects the seller's default in the cart and keeps an explicit choice" do
      expect(product.cart_item({})[:renews_after_duration]).to be(false)

      product.membership_renews_by_default = true
      expect(product.cart_item({})[:renews_after_duration]).to be(true)
      expect(product.cart_item(renews_after_duration: "false")[:renews_after_duration]).to be(false)
      expect(product.cart_item(renews_after_duration: "true")[:renews_after_duration]).to be(true)
    end

    it "ends the membership when a link carries a value it does not know" do
      expect(product.cart_item(renews_after_duration: "no")[:renews_after_duration]).to be(false)
      expect(product.renews_after_duration?("no")).to be(false)
    end

    it "leaves the choice out of the cart line while it is not offered" do
      product.update!(membership_length_choice_enabled: false)

      expect(product.cart_item(renews_after_duration: "true")).not_to have_key(:renews_after_duration)
    end

    it "quotes no length when renewing is the default" do
      expect(product.default_duration_in_months).to eq(6)

      product.membership_renews_by_default = true
      expect(product.default_duration_in_months).to be_nil

      product.membership_length_choice_enabled = false
      expect(product.default_duration_in_months).to eq(6)
    end
  end

  describe "#license_device_limit" do
    let(:product) { create(:product) }

    it "accepts a whole number from 1 to the maximum, or nothing" do
      product.update!(license_device_limit: "3")
      expect(product.reload.license_device_limit).to eq(3)

      product.update!(license_device_limit: nil)
      expect(product.reload.license_device_limit).to be_nil

      [0, -1, Link::MAX_LICENSE_DEVICE_LIMIT + 1, "many"].each do |limit|
        product.license_device_limit = limit
        expect(product).not_to be_valid
        expect(product.errors.full_messages).to eq(["Devices per license key must be between 1 and 1,000"])
      end

      product.is_multiseat_license = true
      expect(product).not_to be_valid
      expect(product.errors.full_messages).to eq(["Devices per seat must be between 1 and 1,000"])
    end

    it "is enforced only while the feature is on" do
      product.license_device_limit = 3
      expect(product.enforced_license_device_limit).to be_nil

      Feature.activate_user(:license_device_limit, product.user)
      expect(product.enforced_license_device_limit).to eq(3)
    end
  end

  describe "#delete! with a stored price below the currency minimum" do
    it "deletes the product instead of raising a validation error" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 9_900)
      # A legacy pair: an INR product whose stored price predates the ₹73 floor.
      product.update_columns(price_currency_type: "inr")
      Price.where(link_id: product.id).update_all(currency: "inr", price_cents: 100)
      product.reload
      expect(product).not_to be_valid

      expect { product.delete! }.not_to raise_error
      expect(product.reload).to be_deleted
    end

    it "still rejects a save that is not a deletion" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 9_900)
      product.update_columns(price_currency_type: "inr")
      Price.where(link_id: product.id).update_all(currency: "inr", price_cents: 100)
      product.reload

      expect { product.update!(name: "Renamed") }.to raise_error(ActiveRecord::RecordInvalid, /must be at least ₹73/)
    end

    it "still rejects a restore of the deleted product" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 9_900)
      product.update_columns(price_currency_type: "inr")
      Price.where(link_id: product.id).update_all(currency: "inr", price_cents: 100)
      product.reload
      product.delete!

      expect { product.mark_undeleted! }.to raise_error(ActiveRecord::RecordInvalid, /must be at least ₹73/)
    end
  end

  describe "a stored price above the $999,999.99 maximum" do
    let(:seller) { create(:user) }
    let(:product) do
      product = create(:product, user: seller, price_cents: 9_900)
      Price.where(link_id: product.id).update_all(price_cents: 100_000_000)
      product.reload
    end

    it "cannot be priced above the maximum on a new product" do
      expect(build(:product, user: seller, price_cents: 100_000_000)).not_to be_valid
    end

    it "lets an unverified seller price a product up to the maximum" do
      expect(build(:product, user: seller, price_cents: 5_000_01)).to be_valid
      expect(build(:product, user: seller, price_cents: 999_999_99)).to be_valid
    end

    it "applies the same maximum to a verified seller" do
      seller.update!(verified: true)

      expect(build(:product, user: seller, price_cents: 100_000_000)).not_to be_valid
    end

    it "cannot be edited into that price" do
      expect { product.update!(price_cents: 100_000_000) }.to raise_error(ActiveRecord::RecordInvalid, /above \$999,999\.99/)
    end

    it "can be unpublished" do
      expect { product.unpublish! }.not_to raise_error
      expect(product.reload.purchase_disabled_at).to be_present
    end

    it "lets an already unpublished product be saved again" do
      product.update_columns(purchase_disabled_at: 1.month.ago)

      expect { product.update!(name: "Renamed") }.not_to raise_error
    end

    it "lets a draft product be saved" do
      product.update_columns(draft: true)

      expect { product.update!(name: "Renamed") }.not_to raise_error
    end

    it "can be deleted" do
      expect { product.delete! }.not_to raise_error
      expect(product.reload).to be_deleted
    end

    it "lets an already deleted product be deleted again" do
      product.delete!

      expect { product.reload.delete! }.not_to raise_error
    end

    it "can be archived" do
      expect { product.update!(archived: true, purchase_disabled_at: product.purchase_disabled_at || Time.current) }.not_to raise_error
      expect(product.reload).to be_archived
    end

    it "can be banned" do
      expect { product.update!(banned_at: Time.current) }.not_to raise_error
      expect(product.reload).to be_banned
    end

    it "still rejects unbanning, which puts the product back on sale" do
      product.update!(banned_at: Time.current)

      expect { product.reload.update!(banned_at: nil) }.to raise_error(ActiveRecord::RecordInvalid, /above \$999,999\.99/)
    end

    it "still rejects a rename while the product is on sale" do
      expect { product.update!(name: "Renamed") }.to raise_error(ActiveRecord::RecordInvalid, /above \$999,999\.99/)
    end

    it "still rejects repricing an unpublished product above the maximum" do
      product.unpublish!

      expect { product.update!(price_cents: 100_000_001) }.to raise_error(ActiveRecord::RecordInvalid, /above \$999,999\.99/)
    end

    it "still rejects publishing the product again" do
      product.unpublish!

      expect { product.publish! }.to raise_error(ActiveRecord::RecordInvalid, /above \$999,999\.99/)
    end

    it "still rejects restoring a deleted product" do
      product.delete!

      expect { product.mark_undeleted! }.to raise_error(ActiveRecord::RecordInvalid, /above \$999,999\.99/)
    end

    it "rejects repricing an unpublished product and leaves the stored price" do
      product.unpublish!

      expect(product.update(price_cents: 100_000_001)).to be false
      expect(product.errors.full_messages.join).to match(/above \$999,999\.99/)
      expect(product.reload.default_price_cents).to eq(100_000_000)
    end
  end
end
