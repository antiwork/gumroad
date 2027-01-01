# frozen_string_literal: true

require "spec_helper"
require "shared_examples/versionable_concern"

describe User, :vcr do
  it_behaves_like "Versionable concern", :user, {
    email: %w(old@example.com),
    payment_address: %w(old-paypal@example.com paypal@example.com)
  }

  # `versions.object_changes` is a general-purpose store that GDPR erasure does not reach and whose
  # rows survive ~10 weeks, so credentials must never enter a diff in the first place
  # (gumroad-private#1781).
  describe "paper trail credential exclusion" do
    with_versioning do
      let(:credential_fields) do
        %w[encrypted_password reset_password_token confirmation_token otp_secret_key
           twitter_oauth_token twitter_oauth_secret facebook_access_token]
      end

      it "never writes a credential into a version diff" do
        user = create(:user)

        user.update!(
          password: "N3wPassw0rd!x",
          reset_password_token: "reset-token-abc",
          confirmation_token: "confirm-token-abc",
          otp_secret_key: ROTP::Base32.random_base32,
          twitter_oauth_token: "tw-token",
          twitter_oauth_secret: "tw-secret",
          facebook_access_token: "fb-token"
        )

        recorded = user.versions.filter_map do |version|
          PaperTrail.serializer.load(version.object_changes)&.keys
        end.flatten.uniq

        expect(recorded & credential_fields).to be_empty
      end

      it "still records the email change history the admin surface reads" do
        user = create(:user, email: "before@example.com")

        user.skip_reconfirmation!
        user.update!(email: "after@example.com", otp_secret_key: ROTP::Base32.random_base32)

        changes = user.versions_for(:email).first.changes
        expect(changes["email"]).to eq(%w[before@example.com after@example.com])
        expect(changes).not_to have_key("otp_secret_key")
      end
    end
  end

  describe "associations" do
    before :each do
      @user = create(:user)
    end

    it "has many links" do
      product = create(:product, user: @user)
      expect(@user.reload.links).to match_array [product]
    end

    it "has many purchases as a purchaser" do
      purchase = create(:purchase, purchaser: @user)
      expect(@user.reload.purchases).to match_array [purchase]
    end

    describe "affiliate associations" do
      let!(:global_affiliate) { @user.global_affiliate }
      let!(:direct_affiliate) { create(:direct_affiliate, affiliate_user: @user) }
      let(:affiliated_products) { create_list(:product, 2) }

      it "has many affiliates as a seller" do
        direct_affiliate = create(:direct_affiliate, seller: @user)
        expect(@user.reload.direct_affiliates).to match_array [direct_affiliate]
      end

      it "has one (live) global affiliate" do
        global_affiliate.mark_deleted!
        live_global_affiliate = GlobalAffiliate.new(affiliate_user: @user, affiliate_basis_points: GlobalAffiliate::AFFILIATE_BASIS_POINTS)
        live_global_affiliate.save(validate: false) # bypass uniqueness validation
        expect(@user.reload.global_affiliate).to eq live_global_affiliate
      end

      it "has many direct affiliate accounts" do
        expect(@user.reload.direct_affiliate_accounts).to match_array [direct_affiliate]
      end

      it "has many affiliate accounts" do
        expect(@user.reload.affiliate_accounts).to match_array [direct_affiliate, global_affiliate]
      end

      it "has many affiliate sales" do
        direct_purchase = create(:purchase, affiliate: direct_affiliate)
        global_purchase = create(:purchase, affiliate: global_affiliate)
        create(:purchase, affiliate: create(:direct_affiliate))

        expect(@user.affiliate_sales).to match_array [direct_purchase, global_purchase]
      end

      it "has many affiliated products" do
        direct_affiliate.products = affiliated_products
        global_affiliate.products << affiliated_products.second

        expect(@user.affiliated_products).to match_array affiliated_products
      end

      it "has many affiliated creators" do
        direct_affiliate.products = affiliated_products
        global_affiliate.products << affiliated_products.second

        expect(@user.affiliated_creators).to match_array affiliated_products.map(&:user)
      end
    end

    describe "collaborator associations" do
      it { is_expected.to have_many(:collaborators).with_foreign_key(:seller_id) }

      describe "#collaborating_products" do
        it "only contains those from collaborations the user have accepted" do
          user = create(:user)

          product1 = create(:product)
          product2 = create(:product)
          product3 = create(:product)

          accepted_collaboration = create(
            :collaborator,
            affiliate_user: user,
            seller: product1.user,
            products: [product1]
          )
          # This is a pending collaboration.
          create(
            :collaborator,
            :with_pending_invitation,
            affiliate_user: user,
            seller: product2.user,
            products: [product2]
          )
          # This is a deleted collaboration.
          create(
            :collaborator,
            affiliate_user: user,
            seller: product3.user,
            products: [product3],
            deleted_at: 1.day.ago
          )

          expect(user.accepted_alive_collaborations).to contain_exactly(accepted_collaboration)
          expect(user.collaborating_products).to contain_exactly(product1)
        end
      end
    end

    it "has_many StripeApplePayDomains" do
      record = StripeApplePayDomain.create(user: @user, domain: "sample.gumroad.com", stripe_id: "sample_stripe_id")
      expect(@user.stripe_apple_pay_domains).to match_array [record]
    end

    it "has many blocked customer objects" do
      blocked_customer_object1 = create(:blocked_customer_object, seller: @user)
      blocked_customer_object2 = create(:blocked_customer_object, object_type: "charge_processor_fingerprint", object_value: "test1234", buyer_email: "john@example.com", seller: @user, blocked_at: DateTime.current)

      expect(@user.blocked_customer_objects).to match_array([blocked_customer_object1, blocked_customer_object2])
    end

    it "has_one yearly stat" do
      yearly_stat = create(:yearly_stat, user: @user)
      expect(@user.yearly_stat).to eq yearly_stat
    end

    it "has_many utm_links" do
      utm_link = create(:utm_link, seller: @user)
      expect(@user.utm_links).to eq [utm_link]
    end

    it { is_expected.to have_many(:seller_communities).class_name("Community").with_foreign_key(:seller_id).dependent(:destroy) }
    it { is_expected.to have_many(:community_chat_messages).dependent(:destroy) }
    it { is_expected.to have_many(:last_read_community_chat_messages).dependent(:destroy) }
    it { is_expected.to have_many(:community_notification_settings).dependent(:destroy) }
    it { is_expected.to have_many(:seller_community_chat_recaps).class_name("CommunityChatRecap").with_foreign_key(:seller_id).dependent(:destroy) }
  end

  describe "scopes" do
    describe ".payment_reminder_risk_state" do
      it "selects creators that are not reviewed, flagged for TOS, or compliant" do
        not_reviewed = create(:user, user_risk_state: "not_reviewed")
        create(:user, user_risk_state: "on_probation")
        create(:user, user_risk_state: "flagged_for_fraud")
        create(:user, user_risk_state: "suspended_for_fraud")
        flagged_for_tos_violation = create(:user, user_risk_state: "flagged_for_tos_violation")
        create(:user, user_risk_state: "suspended_for_tos_violation")
        compliant = create(:user, user_risk_state: "compliant")

        expect(User.payment_reminder_risk_state).to match_array([not_reviewed, flagged_for_tos_violation, compliant])
      end
    end

    describe ".not_suspended" do
      it "selects creators that are not suspended" do
        not_reviewed = create(:user, user_risk_state: "not_reviewed")
        on_probation = create(:user, user_risk_state: "on_probation")
        flagged_for_fraud = create(:user, user_risk_state: "flagged_for_fraud")
        create(:user, user_risk_state: "suspended_for_fraud")
        flagged_for_tos_violation = create(:user, user_risk_state: "flagged_for_tos_violation")
        create(:user, user_risk_state: "suspended_for_tos_violation")
        compliant = create(:user, user_risk_state: "compliant")

        expect(User.not_suspended).to match_array([not_reviewed, on_probation, flagged_for_fraud, flagged_for_tos_violation, compliant])
      end
    end

    describe ".holding_balance_more_than" do
      before do
        @sam = create(:user)
        create(:balance, user: @sam, amount_cents: 10)
        create(:balance, user: @sam, amount_cents: 11, date: 1.day.ago)
        create(:balance, user: @sam, amount_cents: 100, date: 2.days.ago)
        create(:balance, user: @sam, amount_cents: -79, date: 3.days.ago, state: "paid")

        jill = create(:user)
        create(:balance, user: jill, amount_cents: 7)
        create(:balance, user: jill, amount_cents: 10, date: 1.day.ago)
        create(:balance, user: jill, amount_cents: 103, date: 2.days.ago)
        create(:balance, user: jill, amount_cents: 1, date: 3.days.ago, state: "paid")

        @jake = create(:user)
        create(:balance, user: @jake, amount_cents: 8)
        create(:balance, user: @jake, amount_cents: 9, date: 1.day.ago)
        create(:balance, user: @jake, amount_cents: 105, date: 2.days.ago)
        create(:balance, user: @jake, amount_cents: -53, date: 3.days.ago, state: "paid")
      end

      it "returns users who have unpaid balances more than the specified amount" do
        expect(described_class.holding_balance_more_than(120)).to match_array([@sam, @jake])
      end
    end

    describe ".holding_balance" do
      before do
        @sam = create(:user)
        create(:balance, user: @sam, amount_cents: 1)
        create(:balance, user: @sam, amount_cents: -79, date: 3.days.ago, state: "paid")

        jill = create(:user)
        create(:balance, user: jill, amount_cents: -1, date: 2.days.ago)
        create(:balance, user: jill, amount_cents: 142, date: 3.days.ago, state: "paid")

        @jake = create(:user)
        create(:balance, user: @jake, amount_cents: 12, date: 1.day.ago)
        create(:balance, user: @jake, amount_cents: -53, date: 3.days.ago, state: "paid")
      end

      it "returns users who have unpaid balances more than 0" do
        expect(described_class.holding_balance).to match_array([@sam, @jake])
      end
    end

    describe ".holding_non_zero_balance" do
      before do
        @sam = create(:user)
        create(:balance, user: @sam, amount_cents: 10)
        create(:balance, user: @sam, amount_cents: 11, date: 1.day.ago)
        create(:balance, user: @sam, amount_cents: -100, date: 2.days.ago)
        create(:balance, user: @sam, amount_cents: 79, date: 3.days.ago, state: "paid")

        jill = create(:user)
        create(:balance, user: jill, amount_cents: 20)
        create(:balance, user: jill, amount_cents: 121, date: 1.day.ago)
        create(:balance, user: jill, amount_cents: -141, date: 2.days.ago)
        create(:balance, user: jill, amount_cents: 1, date: 3.days.ago, state: "paid")

        @jake = create(:user)
        create(:balance, user: @jake, amount_cents: 20)
        create(:balance, user: @jake, amount_cents: 12, date: 1.day.ago)
        create(:balance, user: @jake, amount_cents: 21, date: 2.days.ago)
        create(:balance, user: @jake, amount_cents: -53, date: 3.days.ago, state: "paid")
      end

      it "returns users who have non-zero unpaid balances" do
        expect(described_class.holding_non_zero_balance).to match_array([@sam, @jake])
      end
    end
  end

  describe "has_cdn_url" do
    before do
      stub_const("CDN_URL_MAP", { "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}" => "https://public-files.gumroad.com", "#{AWS_S3_ENDPOINT}/gumroad/" => "https://public-files.gumroad.com/res/gumroad/" })
      puts "CDN_URL_MAP: #{CDN_URL_MAP}"
      puts "AWS_S3_ENDPOINT: #{AWS_S3_ENDPOINT}"
    end

    describe "#subscribe_preview_url" do
      before do
        @user_with_preview = create(:user, :with_subscribe_preview)
      end

      it "returns CDN URL" do
        key = @user_with_preview.subscribe_preview.key
        expect(@user_with_preview.subscribe_preview_url).to eq("https://public-files.gumroad.com/#{key}")
      end
    end

    describe "#resized_avatar_url" do
      before do
        @user = create(:user, :with_avatar)
      end

      it "returns CDN URL" do
        variant = @user.avatar.variant(resize_to_limit: [256, 256]).processed.key
        expect(@user.resized_avatar_url(size: 256)).to match("https://public-files.gumroad.com/#{variant}")
      end

      it "regenerates the resized avatar when its file is gone from storage" do
        orphaned_key = @user.avatar.variant(resize_to_limit: [256, 256]).processed.key
        @user.avatar.blob.service.delete(orphaned_key)

        url = @user.reload.resized_avatar_url(size: 256)

        expect(url).not_to include(orphaned_key)
        expect(url).to start_with("https://public-files.gumroad.com/")
        expect(@user.avatar.blob.service.exist?(url.split("/").last)).to be(true)
      end
    end

    describe "#avatar_url" do
      before do
        @user = create(:user, :with_avatar)
      end

      # The request serves the upload and leaves the resize to GenerateAvatarVariantJob,
      # whose variant is served once the job has run.
      def expect_upload_until_resized(missing_key: nil)
        GenerateAvatarVariantJob.jobs.clear
        expect(@user.reload.avatar_url).to eq(@user.avatar.url)
        expect(GenerateAvatarVariantJob).to have_enqueued_sidekiq_job(@user.id)

        GenerateAvatarVariantJob.drain

        url = @user.reload.avatar_url
        rebuilt_key = @user.reload.avatar_variant.key
        expect(rebuilt_key).not_to eq(missing_key)
        expect(url).to eq("https://public-files.gumroad.com/#{rebuilt_key}")
        expect(@user.avatar.blob.service.exist?(rebuilt_key)).to be(true)
      end

      it "returns CDN URL" do
        variant_key = @user.avatar_variant.key

        expect(@user.reload.avatar_url).to eq("https://public-files.gumroad.com/#{variant_key}")
      end

      it "serves the upload and queues the resize instead of resizing during the request" do
        GenerateAvatarVariantJob.jobs.clear
        expect(@user.avatar_url).to eq(@user.avatar.url)
        expect(@user.avatar.blob.variant_records).to be_empty
        # Nothing is cached until there is a variant to serve.
        expect(Rails.cache.read("attachment_#{@user.avatar.id}_variant_url_v3")).to be_nil

        expect_upload_until_resized
      end

      it "caches the variant URL under a versioned key so previously cached 128px URLs are not reused" do
        @user.avatar_variant
        # The older cache keys hold URLs for the smaller 128x128 variants we
        # used to serve, and for variants written before we checked that the
        # resized file still existed. A stale value there must not leak into
        # what we serve now — only the newest key should be read.
        Rails.cache.write("attachment_#{@user.avatar.id}_variant_url", "https://example.com/stale-128px-url")
        Rails.cache.write("attachment_#{@user.avatar.id}_variant_url_v2", "https://example.com/stale-unchecked-url")

        expect(@user.avatar_url).not_to include("stale-128px-url")
        expect(@user.avatar_url).not_to include("stale-unchecked-url")
        expect(Rails.cache.read("attachment_#{@user.avatar.id}_variant_url_v3")).to eq(
          { url: @user.avatar_variant.url, key: @user.avatar_variant.key }
        )
      end

      it "regenerates the avatar when the file behind an already cached URL disappears" do
        # The cached URL is served for a day, so a variant that vanishes after
        # the entry is written must not keep being handed out for the rest of
        # that day. The variant's storage key is cached next to the URL so
        # every cache hit can confirm the file is still there.
        @user.avatar_variant
        stale_url = @user.reload.avatar_url
        stale_key = @user.reload.avatar_variant.key
        expect(stale_url).to include(stale_key)

        @user.avatar.blob.service.delete(stale_key)
        # Clear only the presence shortcut: the URL entry stays, which is
        # exactly the situation being tested.
        Rails.cache.delete("active_storage_variant_present_#{stale_key}")

        expect_upload_until_resized(missing_key: stale_key)
      end

      it "regenerates the resized avatar and serves a working URL when its file is gone from storage" do
        # Active Storage treats a variant as processed as soon as its database
        # row exists, so without the storage check this would serve a URL for a
        # file that is no longer there — a 403 for the seller, forever.
        orphaned = @user.avatar.variant(resize_to_limit: [400, 400]).processed
        orphaned_key = orphaned.key
        orphaned_record_id = orphaned.image.record.id
        @user.avatar.blob.service.delete(orphaned_key)

        expect_upload_until_resized(missing_key: orphaned_key)
        expect(ActiveStorage::VariantRecord.where(id: orphaned_record_id)).not_to exist
      end

      it "rebuilds a variant whose image is gone" do
        record = @user.avatar.variant(resize_to_limit: [400, 400]).processed.image.record
        record.image.attachment.delete

        expect_upload_until_resized
        expect(ActiveStorage::VariantRecord.where(id: record.id)).not_to exist
      end

      it "keeps serving the existing URL when the storage lookup itself fails" do
        # A failed lookup is not evidence the file is gone, and regenerating
        # every avatar because storage was briefly unreachable would be worse
        # than serving the URL we already have.
        variant_key = @user.avatar_variant.key
        Rails.cache.clear
        allow_any_instance_of(ActiveStorage::Service::S3Service).to receive(:exist?).and_raise(Aws::S3::Errors::ServiceError.new(nil, "boom"))

        expect(@user.reload.avatar_url).to eq("https://public-files.gumroad.com/#{variant_key}")
      end

      it "regenerates the avatar even when the missing file was confirmed present earlier" do
        # The presence cache only exists to spare repeated storage lookups. It
        # must never be what a freshly cached URL is based on, or a variant that
        # disappears just after being confirmed would be served for the presence
        # lifetime and then get a fresh URL entry on top of it.
        orphaned = @user.avatar.variant(resize_to_limit: [400, 400]).processed
        orphaned_key = orphaned.key
        Rails.cache.write("active_storage_variant_present_#{orphaned_key}", true)
        @user.avatar.blob.service.delete(orphaned_key)

        expect(@user.reload.avatar_url).not_to include(orphaned_key)
        expect(Rails.cache.read("active_storage_variant_present_#{orphaned_key}")).to be_nil
        expect_upload_until_resized(missing_key: orphaned_key)
      end

      it "heals a variant that disappeared while it was cached as present, once that entry expires" do
        # Checking storage on every read is not affordable on pages that show
        # many sellers, so a confirmation is remembered for a few minutes and a
        # variant that vanishes inside that window keeps being served. This
        # pins how long that can last: once the confirmation expires the next
        # read notices the file is gone and rebuilds the avatar, without having
        # to wait for the much longer URL entry to expire.
        @user.avatar_variant
        stale_url = @user.reload.avatar_url
        stale_key = @user.reload.avatar_variant.key
        expect(stale_url).to include(stale_key)

        @user.avatar.blob.service.delete(stale_key)

        # Still inside the confirmation window: the dead URL is served.
        expect(@user.reload.avatar_url).to eq(stale_url)

        travel_to(User::AVATAR_VARIANT_PRESENCE_CACHE_TTL.from_now + 1.second) do
          expect_upload_until_resized(missing_key: stale_key)
        end
      end

      it "bounds how long a broken avatar is served to minutes, not the URL cache lifetime" do
        # The confirmation window is the worst case for a seller whose variant
        # disappears, so it must stay far below the day-long URL cache. If
        # someone lengthens it, this fails rather than quietly restoring the
        # hours-long outage the storage check was added to remove.
        expect(User::AVATAR_VARIANT_PRESENCE_CACHE_TTL).to be <= 5.minutes
        expect(User::AVATAR_VARIANT_PRESENCE_CACHE_TTL).to be < User::AVATAR_VARIANT_URL_CACHE_TTL
      end

      it "does not extend the cached URL's lifetime when serving it" do
        # The bound above only holds because a cache hit returns without
        # rewriting the URL entry. If a hit rewrote it, the day-long expiry
        # would be pushed back on every read, so a frequently viewed seller's
        # entry would never expire and the storage key cached beside it would
        # be the only thing left catching a variant that had gone missing.
        @user.avatar_variant
        @user.reload.avatar_url
        url_cache_key = "attachment_#{@user.avatar.id}_variant_url_v3"
        cached_entry = Rails.cache.read(url_cache_key)
        expect(cached_entry[:url]).to be_present

        url_cache_writes = 0
        allow(Rails.cache).to receive(:write).and_wrap_original do |original, *args, **kwargs|
          url_cache_writes += 1 if args.first == url_cache_key
          original.call(*args, **kwargs)
        end

        # The cache holds the raw storage URL; avatar_url serves it through the CDN.
        expect(@user.reload.avatar_url).to include(cached_entry[:key])
        expect(url_cache_writes).to eq(0)
      end
    end

    describe "#avatar_variant" do
      it "resizes the avatar to at most 400x400 so it stays sharp on Retina screens" do
        user = create(:user, :with_avatar)

        expect(user.avatar).to receive(:variant).with(resize_to_limit: [400, 400]).and_call_original
        variant = user.avatar_variant
        expect(variant.variation.transformations[:resize_to_limit]).to eq([400, 400])
      end

      it "returns nil when no avatar is attached" do
        expect(create(:user).avatar_variant).to be_nil
      end
    end

    describe "#financial_annual_report_url_for" do
      context "when no annual reports attached" do
        let(:user) { create(:user) }

        it "returns nil" do
          expect(user.financial_annual_report_url_for(year: 2022)).to eq(nil)
        end
      end

      context "when annual report does not exist for year param" do
        let(:user) { create(:user, :with_annual_report) }

        it "returns nil" do
          expect(user.financial_annual_report_url_for(year: 2011)).to eq(nil)
        end
      end

      context "when annual report exists" do
        let(:user) { create(:user, :with_annual_report) }

        it "returns report URL for the current year by default" do
          expect(user.financial_annual_report_url_for).to match("https://public-files.gumroad.com/")
        end

        context "for a previous year" do
          let(:year) { 2019 }

          it "returns report URL for the selected year" do
            blob = ActiveStorage::Blob.create_and_upload!(
              io: Rack::Test::UploadedFile.new(Rails.root.join("spec", "support", "fixtures", "followers_import.csv"), "text/csv"),
              filename: "Financial Annual Report #{year}.csv",
              metadata: { year: }
            )
            blob.analyze
            user.annual_reports.attach(blob)

            expect(user.financial_annual_report_url_for(year:)).to eq("https://public-files.gumroad.com/#{blob.key}")
          end
        end
      end
    end
  end

  describe "#resend_confirmation_wait" do
    let(:user) { create(:user) }

    it "is zero when no confirmation was ever sent" do
      user.update_column(:confirmation_sent_at, nil)

      expect(user.resend_confirmation_wait).to eq(0)
    end

    it "counts the seconds left in the one-minute floor" do
      user.update_column(:confirmation_sent_at, 20.seconds.ago)

      expect(user.resend_confirmation_wait).to be_between(39, 40)
    end

    it "is zero once the floor has passed" do
      user.update_column(:confirmation_sent_at, 61.seconds.ago)

      expect(user.resend_confirmation_wait).to eq(0)
    end
  end

  describe "#resend_confirmation_instructions" do
    let(:user) { create(:user) }

    before { user.update_column(:confirmed_at, nil) }

    it "queues one email and returns true" do
      expect(user.resend_confirmation_instructions).to eq(true)
      expect(ResendConfirmationEmailJob).to have_enqueued_sidekiq_job(user.id)
      expect(user.reload.confirmation_sent_at).to be_within(5.seconds).of(Time.current)
    end

    it "returns false and queues nothing inside the one-minute floor" do
      user.update_column(:confirmation_sent_at, 10.seconds.ago)

      expect { expect(user.resend_confirmation_instructions).to eq(false) }
        .not_to change { ResendConfirmationEmailJob.jobs.size }
    end

    it "queues only one email when two stale copies of the user resend at once" do
      first = User.find(user.id)
      second = User.find(user.id)

      expect { first.resend_confirmation_instructions; second.resend_confirmation_instructions }
        .to change { ResendConfirmationEmailJob.jobs.size }.by(1)
    end
  end

  describe "#display_name" do
    context "when name is present" do
      before do
        @user = create(:user, name: "Test name")
      end

      it "returns name" do
        expect(@user.display_name).to eq "Test name"
      end
    end

    context "when name is blank" do
      before do
        @user = create(:user, name: "", username: nil)
      end

      context "when 'prefer_email_over_default_username' is set to true" do
        subject(:display_name) { @user.display_name(prefer_email_over_default_username: true) }

        context "when a custom username is not set" do
          it "returns email" do
            expect(@user.username).to eq(@user.external_id)
            expect(display_name).to eq(@user.email)
          end
        end

        context "when a custom username is set" do
          before do
            @user.update!(username: "johndoe")
          end

          it "returns custom username" do
            expect(display_name).to eq("johndoe")
          end
        end
      end

      context "when 'prefer_email_over_default_username' is set to false" do
        subject(:display_name) { @user.display_name }

        context "when a custom username is not set" do
          it "returns username" do
            expect(display_name).to eq(@user.username)
          end
        end

        context "when a custom username is set" do
          before do
            @user.update!(username: "johndoe")
          end

          it "returns username" do
            expect(display_name).to eq("johndoe")
          end
        end
      end
    end
  end

  describe "#support_or_form_email" do
    let(:support_email) { "support-email@example.com" }
    let(:email) { "seller-email@example.com" }

    context "when support_email is set" do
      it "returns the support_email value" do
        user = create(:user, email:, support_email:)

        expect(user.support_or_form_email).to eq(support_email)
      end
    end

    context "when support_email is absent" do
      it "returns the email value" do
        user = create(:user, email:)

        expect(user.support_or_form_email).to eq(email)
      end
    end
  end

  describe "#product_level_support_emails" do
    let(:user) { create(:user) }
    let!(:product1) { create(:product, user:, support_email: "1+2@example.com") }
    let!(:product2) { create(:product, user:, support_email: "1+2@example.com") }
    let!(:product3) { create(:product, user:, support_email: "3@example.com") }
    let!(:product4) { create(:product, user:, support_email: nil) }

    it "returns the user's product support emails" do
      result = user.product_level_support_emails

      expect(result).to contain_exactly(
        {
          email: "1+2@example.com",
          product_ids: [product1.external_id, product2.external_id],
        },
        {
          email: "3@example.com",
          product_ids: [product3.external_id],
        }
      )
    end
  end

  describe "#update_product_level_support_emails!" do
    let(:user) { create(:user) }
    let!(:product1) { create(:product, user:, support_email: "old1@example.com") }
    let!(:product2) { create(:product, user:, support_email: "old2@example.com") }
    let!(:product3) { create(:product, user:, support_email: "old3@example.com") }

    it "updates products support emails" do
      user.update_product_level_support_emails!(
        [
          { email: "new1+2@example.com", product_ids: [product1.external_id, product2.external_id] }
        ]
      )

      expect(product1.reload.support_email).to eq("new1+2@example.com")
      expect(product2.reload.support_email).to eq("new1+2@example.com")
      expect(product3.reload.support_email).to eq(nil)
    end
  end

  describe "#has_valid_payout_info?" do
    let(:user) { create(:user) }

    it "returns true if the user has valid PayPal account info" do
      allow(PaypalPayoutProcessor).to receive(:has_valid_payout_info?).and_return(true)
      expect(user.has_valid_payout_info?).to eq true
    end

    it "returns true if the user has valid Stripe account info" do
      allow(StripePayoutProcessor).to receive(:has_valid_payout_info?).and_return(true)
      expect(user.has_valid_payout_info?).to eq true
    end

    it "returns false if the user has neither PayPal nor Stripe account info" do
      expect(user.has_valid_payout_info?).to eq false
    end
  end

  describe "merchant_account" do
    let(:user) { create(:user) }

    describe "user has no merchant accounts" do
      it "returns nil" do
        expect(user.merchant_account("charge-processor-id")).to eq(nil)
      end
    end

    describe "user has one merchant account" do
      let(:merchant_account_1) { create(:merchant_account, user:, charge_processor_id: "charge-processor-id-1") }

      before do
        merchant_account_1
      end

      it "returns the merchant account if matching charge processor id" do
        expect(user.merchant_account("charge-processor-id-1")).to eq(merchant_account_1)
      end

      it "returns nil if stripe merchant account is for cross-border payouts only and can not accept charges" do
        create(:merchant_account, user:, country: "TH")
        expect(user.merchant_account("stripe")).to be nil
      end

      it "returns the merchant account if it can accept charges" do
        merchant_account = create(:merchant_account, user:, country: "HK")
        expect(user.merchant_account("stripe")).to eq(merchant_account)
      end

      it "returns nil if not matching charge processor id" do
        expect(user.merchant_account("charge-processor-id-2")).to eq(nil)
      end
    end

    describe "user has multiple merchant accounts" do
      let(:merchant_account_1) { create(:merchant_account, user:, charge_processor_id: "charge-processor-id-1") }
      let(:merchant_account_2) { create(:merchant_account, user:, charge_processor_id: "charge-processor-id-2") }

      before do
        merchant_account_1
        merchant_account_2
      end

      it "returns the merchant account if matching charge processor id" do
        expect(user.merchant_account("charge-processor-id-1")).to eq(merchant_account_1)
        expect(user.merchant_account("charge-processor-id-2")).to eq(merchant_account_2)
      end

      it "returns nil if not matching charge processor id" do
        expect(user.merchant_account("charge-processor-id-3")).to eq(nil)
      end
    end

    describe "merchant migration enabled" do
      before do
        @creator = create(:user)
        create(:user_compliance_info, user: @creator)
        Feature.activate_user(:merchant_migration, @creator)
        @stripe_account = create(:merchant_account_stripe, user: @creator)
        @stripe_connect_account = create(:merchant_account_stripe_connect, user: @creator)
      end

      it "returns the Stripe Connect account if present and merchant migration is enabled" do
        expect(@creator.merchant_account(StripeChargeProcessor.charge_processor_id)).to eq(@stripe_connect_account)

        Feature.deactivate_user(:merchant_migration, @creator)
        @creator.check_merchant_account_is_linked = true
        @creator.save!

        expect(@creator.merchant_account(StripeChargeProcessor.charge_processor_id)).to eq(@stripe_connect_account)
      end

      it "returns the custom stripe merchant account if no Stripe Connect account present" do
        @stripe_connect_account.mark_deleted!
        expect(@creator.merchant_account(StripeChargeProcessor.charge_processor_id)).to eq(@stripe_account)
      end

      it "returns the custom stripe merchant account if merchant migration is not enabled" do
        Feature.deactivate_user(:merchant_migration, @creator)
        expect(@creator.merchant_account(StripeChargeProcessor.charge_processor_id)).to eq(@stripe_account)
      end

      it "returns nil if neither Stripe Connect nor custom stripe merchant account present" do
        @stripe_connect_account.mark_deleted!
        @stripe_account.mark_deleted!
        expect(@creator.merchant_account(StripeChargeProcessor.charge_processor_id)).to be nil
      end
    end
  end

  describe "#profile_url" do
    let(:seller) { create(:named_seller) }

    it "returns the subdomain of the user by default" do
      expect(seller.profile_url).to eq("http://seller.test.gumroad.com:31337")
    end

    context "when given a custom domain" do
      it "returns the custom domain" do
        expect(seller.profile_url(custom_domain_url: "https://example.com")).to eq("https://example.com")
      end
    end

    context "when recommended_by is specified" do
      it "adds a query parameter" do
        expect(seller.profile_url(recommended_by: "discover")).to eq("http://seller.test.gumroad.com:31337?recommended_by=discover")
        expect(seller.profile_url(custom_domain_url: "https://example.com", recommended_by: "discover")).to eq("https://example.com?recommended_by=discover")
      end
    end
  end

  describe "#subdomain_with_protocol" do
    it "returns subdomain_with_protocol of the user after converting underscores to hyphens" do
      @creator = create(:user)
      # We don't support underscores in username now, but we need to generate subdomain_with_protocol for
      # old creators who have underscores in their username.
      @creator.update_column(:username, "test_user_1")
      stub_const("ROOT_DOMAIN", "test-root.gumroad.com")
      expect(@creator.subdomain_with_protocol).to eq "http://test-user-1.test-root.gumroad.com"
    end
  end

  describe "#subdomain" do
    it "returns subdomain of the user after converting underscores to hyphens" do
      @creator = create(:user)
      # We don't support underscores in username now, but we need to generate subdomain_with_protocol for
      # old creators who have underscores in their username.
      @creator.update_column(:username, "test_user_1")
      stub_const("ROOT_DOMAIN", "test-root.gumroad.com")
      expect(@creator.subdomain).to eq "test-user-1.test-root.gumroad.com"
    end
  end

  describe "#custom_html_store_hostnames" do
    it "includes the seller's subdomain" do
      creator = create(:user, username: "john")

      expect(creator.custom_html_store_hostnames).to eq([URI("#{PROTOCOL}://#{creator.subdomain}").host])
    end

    it "includes a live custom domain alongside the subdomain" do
      creator = create(:user, username: "jane")
      create(:custom_domain, :verified_with_certificate, user: creator, domain: "store.example.com")

      expect(creator.reload.custom_html_store_hostnames).to match_array(
        [URI("#{PROTOCOL}://#{creator.subdomain}").host, "store.example.com"]
      )
    end

    it "leaves out a custom domain that has not been verified" do
      creator = create(:user, username: "joan")
      create(:custom_domain, user: creator, domain: "unproven.example.com").set_ssl_certificate_issued_at!

      expect(creator.reload.custom_html_store_hostnames).not_to include("unproven.example.com")
    end

    it "leaves out a verified custom domain whose SSL certificate has gone stale" do
      creator = create(:user, username: "joyce")
      create(:custom_domain, :verified_with_certificate, user: creator, domain: "expired.example.com")
        # Past the certificate's real lifetime. A two-week-old certificate is the normal
        # steady state, not a stale one — see CustomDomain::CERTIFICATE_LIFETIME.
        .update!(ssl_certificate_issued_at: (CustomDomain::CERTIFICATE_LIFETIME + 1.day).ago)

      expect(creator.reload.custom_html_store_hostnames).not_to include("expired.example.com")
    end

    it "leaves out a deleted custom domain" do
      creator = create(:user, username: "jess")
      create(:custom_domain, :verified_with_certificate, user: creator, domain: "gone.example.com").mark_deleted!

      expect(creator.reload.custom_html_store_hostnames).not_to include("gone.example.com")
    end

    it "never includes a shared Gumroad host" do
      creator = create(:user, username: "jem")

      expect(creator.custom_html_store_hostnames).not_to include(*VALID_REQUEST_HOSTS)
    end

    it "is just the subdomain when the seller has no username (subdomain falls back to their id)" do
      creator = create(:user, username: nil)

      expect(creator.custom_html_store_hostnames).to eq([URI("#{PROTOCOL}://#{creator.subdomain}").host])
    end
  end

  describe ".find_by_hostname" do
    before do
      @creator_without_username = create(:user, username: nil)
      @creator_with_subdomain = create(:user, username: "john")
      @creator_with_custom_domain = create(:user, username: "jane")
      create(:custom_domain, domain: "example.com", user: @creator_with_custom_domain)

      @root_hostname = URI("#{PROTOCOL}://#{ROOT_DOMAIN}").host
    end

    it "returns nil if blank hostname provided" do
      expect(User.find_by_hostname("")).to eq(nil)
      expect(User.find_by_hostname(nil)).to eq(nil)
    end

    it "finds user by subdomain" do
      expect(User.find_by_hostname("john.#{@root_hostname}")).to eq(@creator_with_subdomain)
    end

    it "finds user by custom domain" do
      expect(User.find_by_hostname("example.com")).to eq(@creator_with_custom_domain)
    end
  end

  describe "#two_factor_authentication_enabled" do
    before do
      @user = create(:user, skip_enabling_two_factor_authentication: false)
    end

    it "sets two_factor_authentication_enabled to true by default" do
      expect(@user.two_factor_authentication_enabled).to eq true
    end
  end

  describe "#set_refund_fee_notice_shown" do
    it "sets refund_fee_notice_shown to true by default" do
      expect(create(:user).refund_fee_notice_shown?).to eq true
    end
  end

  describe "#set_refund_policy_enabled" do
    it "sets refund_policy_enabled to true by default" do
      expect(create(:user).refund_policy_enabled?).to eq true
    end

    context "when seller_refund_policy_disabled_for_all feature flag is set to true" do
      before do
        Feature.activate(:seller_refund_policy_disabled_for_all)
      end

      it "sets refund_policy_enabled to false" do
        user = create(:user)
        expect(user.refund_policy_enabled?).to eq true
        expect(user.account_level_refund_policy_enabled?).to eq false
        Feature.deactivate(:seller_refund_policy_disabled_for_all)
        expect(user.refund_policy_enabled?).to eq true
        expect(user.account_level_refund_policy_enabled?).to eq true
      end
    end

    context "when seller_refund_policy_new_users_enabled feature flag is set to true" do
      before do
        Feature.deactivate(:seller_refund_policy_new_users_enabled)
      end

      it "sets refund_policy_enabled to false" do
        expect(create(:user).refund_policy_enabled?).to eq false
      end
    end
  end

  describe "#account_level_refund_policy_enabled?" do
    let(:user) { create(:user) }

    it { expect(user.account_level_refund_policy_enabled?).to be true }

    context "with account_level_refund_policy_delayed_for_sellers feature flag" do
      before { Feature.activate_user(:account_level_refund_policy_delayed_for_sellers, user) }

      context "with time" do
        it "returns false before LAST_ALLOWED_TIME_FOR_PRODUCT_LEVEL_REFUND_POLICY" do
          travel_to(User::LAST_ALLOWED_TIME_FOR_PRODUCT_LEVEL_REFUND_POLICY) do
            expect(user.account_level_refund_policy_enabled?).to be false
          end
        end

        it "returns true after LAST_ALLOWED_TIME_FOR_PRODUCT_LEVEL_REFUND_POLICY" do
          travel_to(User::LAST_ALLOWED_TIME_FOR_PRODUCT_LEVEL_REFUND_POLICY + 1.second) do
            expect(user.account_level_refund_policy_enabled?).to be true
          end
        end
      end
    end

    context "with seller_refund_policy_disabled_for_all" do
      before { Feature.activate(:seller_refund_policy_disabled_for_all) }
      it { expect(user.account_level_refund_policy_enabled?).to be false }
    end
  end

  describe "#refund_policy_settings_editable?" do
    let(:user) { create(:user) }

    it "returns true when account-level refund policies are enabled" do
      expect(user.refund_policy_settings_editable?).to be true
    end

    it "returns false when a refund policy is enforced on the account, even with account-level refund policies enabled" do
      user.update!(refund_policy_enforced: true)

      expect(user.refund_policy_settings_editable?).to be false
    end

    context "with seller_refund_policy_disabled_for_all" do
      before { Feature.activate(:seller_refund_policy_disabled_for_all) }

      it "returns false when no refund policy is enforced" do
        expect(user.refund_policy_settings_editable?).to be false
      end

      it "returns false when a refund policy is enforced on the account" do
        user.update!(refund_policy_enabled: false, refund_policy_enforced: true)

        expect(user.refund_policy_settings_editable?).to be false
      end
    end
  end

  describe "#takes_buyer_refund_requests?" do
    let(:user) { create(:user) }

    it "is true until the seller turns buyer refund requests off" do
      expect(user.takes_buyer_refund_requests?).to be true

      user.update!(disable_buyer_refund_requests: true)

      expect(user.reload.takes_buyer_refund_requests?).to be false
    end

    it "is true while a refund policy is enforced on the account, and the seller's choice counts again afterwards" do
      user.update!(disable_buyer_refund_requests: true, refund_policy_enforced: true)
      expect(user.takes_buyer_refund_requests?).to be true

      user.update!(refund_policy_enforced: false)
      expect(user.takes_buyer_refund_requests?).to be false
    end
  end

  describe "#paypal_payout_email" do
    let(:user) { create(:user, payment_address: "payme@example.com") }

    it "returns the payment_address if it is present" do
      expect(user.paypal_payout_email).to eq "payme@example.com"

      create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
      expect(user.paypal_payout_email).to eq "payme@example.com"
    end

    it "returns the email associated with connected PayPal account if payment_address is not present" do
      expect(user.paypal_payout_email).to eq "payme@example.com"

      create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
      user.update!(payment_address: "")
      expect(user.paypal_payout_email).to eq "sb-byx2u2205460@business.example.com"
    end

    it "returns nil if neither the payment_address nor connected PayPal account are present" do
      user.update!(payment_address: "")
      expect(user.paypal_payout_email).to eq nil
    end

    it "returns nil if payment_address is blank and connected PayPal account details are not available" do
      user.update!(payment_address: "")
      create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
      allow_any_instance_of(MerchantAccount).to receive(:paypal_account_details).and_return(nil)

      expect(user.paypal_payout_email).to eq nil
    end
  end

  describe "#build_user_compliance_info" do
    before do
      @user = build(:user)
    end

    it "sets json_data of user_compliance_info to an empty json" do
      expect(@user.build_user_compliance_info.attributes["json_data"]).to eq({})
    end
  end

  describe "staff privileges on account closure" do
    let(:staff) { create(:user, is_team_member: true, announcement_notification_enabled: false) }
    let(:gumroad) { create(:user, email: ApplicationMailer::ADMIN_EMAIL, is_team_member: true) }
    let!(:membership) { create(:team_membership, seller: gumroad, user: staff) }

    it "clears the closing user's staff flag and preserves memberships and other flags" do
      other_membership = create(:team_membership, user: staff)
      memberships = staff.user_memberships.reload.map(&:attributes)

      expect(staff.deactivate!).to eq(true)

      expect(staff.reload).not_to be_is_team_member
      expect(staff.announcement_notification_enabled).to eq(false)
      expect(staff.user_memberships.reload.map(&:attributes)).to eq(memberships)
      expect(gumroad.reload).to be_is_team_member
      expect(other_membership.reload).not_to be_deleted

      staff.reactivate!
      expect(staff.reload).to be_alive
      expect(staff).not_to be_is_team_member
      expect(staff.member_of?(gumroad)).to eq(true)
    end

    it "preserves flags changed after the member was loaded" do
      allow_any_instance_of(TeamMembership).to receive(:user).and_wrap_original do |original, *args|
        member = original.call(*args)
        if member.id == staff.id
          User.where(id: member.id).update_all(User.set_flag_sql(:announcement_notification_enabled, true))
        end
        member
      end

      expect(gumroad.deactivate!).to eq(true)
      expect(staff.reload).not_to be_is_team_member
      expect(staff.announcement_notification_enabled).to eq(true)
    end

    with_versioning do
      it "rolls back staff removal when PaperTrail cannot persist the member audit" do
        versions_count = PaperTrail::Version.count
        allow_any_instance_of(PaperTrail::Version).to receive(:save!).and_wrap_original do |original, *args|
          version = original.receiver
          if version.item_type == "User" && version.item_id == staff.id
            raise ActiveRecord::RecordInvalid, version
          end
          original.call(*args)
        end

        expect(gumroad.deactivate!).to eq(false)
        expect(gumroad.reload).to be_alive
        expect(staff.reload).to be_is_team_member
        expect(PaperTrail::Version.count).to eq(versions_count)
      end

      it "audits staff removal when Gumroad closes without deleting memberships" do
        other_member = create(:user, is_team_member: true)
        create(:team_membership, seller: gumroad, user: other_member, role: TeamMembership::ROLE_SUPPORT)
        unrelated_staff = create(:user, is_team_member: true)
        create(:team_membership, seller: gumroad, user: unrelated_staff, deleted_at: 1.day.ago)
        memberships = TeamMembership.order(:id).map(&:attributes)
        old_flags = staff.flags

        expect(gumroad.deactivate!).to eq(true)

        expect(gumroad.reload).not_to be_is_team_member
        expect(staff.reload).not_to be_is_team_member
        expect(other_member.reload).not_to be_is_team_member
        expect(unrelated_staff.reload).to be_is_team_member
        expect(staff.flags).to eq(old_flags & ~User.flag_mapping["flags"][:is_team_member])
        expect(staff.versions.last.changeset["flags"]).to eq([old_flags, staff.flags])
        expect(TeamMembership.order(:id).map(&:attributes)).to eq(memberships)

        gumroad.reactivate!
        expect(staff.reload.member_of?(gumroad)).to eq(true)
        expect(staff).not_to be_is_team_member
      end

      it "rolls back closure, staff changes, and their audit rows when cleanup before staff revocation fails" do
        versions_count = PaperTrail::Version.count
        allow(gumroad).to receive(:cancel_active_subscriptions!).and_raise("cleanup failed")

        expect(gumroad.deactivate!).to eq(false)

        expect(gumroad.reload).to be_alive
        expect(gumroad).to be_is_team_member
        expect(staff.reload).to be_is_team_member
        expect(membership.reload).not_to be_deleted
        expect(PaperTrail::Version.count).to eq(versions_count)
      end

      it "rolls back staff changes and audits when custom domain cleanup fails" do
        domain = create(:custom_domain, user: gumroad)
        versions_count = PaperTrail::Version.count
        allow(gumroad).to receive(:custom_domain).and_return(domain)
        allow(domain).to receive(:mark_deleted!).and_raise("domain cleanup failed")

        expect(gumroad.deactivate!).to eq(false)
        expect(gumroad.reload).to be_alive
        expect(gumroad).to be_is_team_member
        expect(staff.reload).to be_is_team_member
        expect(domain.reload).not_to be_deleted
        expect(PaperTrail::Version.count).to eq(versions_count)
      end

      it "rolls back earlier member changes if a staff update fails" do
        failing_staff = create(:user, is_team_member: true)
        create(:team_membership, seller: gumroad, user: failing_staff)
        versions_count = PaperTrail::Version.count
        allow(User).to receive(:_update_record).and_wrap_original do |original, *args|
          raise ActiveRecord::StatementInvalid, "staff write failed" if args.last["id"] == failing_staff.id
          original.call(*args)
        end

        expect(gumroad.deactivate!).to eq(false)

        expect(gumroad.reload).to be_alive
        expect(gumroad).to be_is_team_member
        expect(staff.reload).to be_is_team_member
        expect(failing_staff.reload).to be_is_team_member
        expect(PaperTrail::Version.count).to eq(versions_count)
      end
    end
  end

  describe "#deactivate!" do
    before do
      @user = create(:user)

      @user.fetch_or_build_user_compliance_info.dup_and_save! do |new_compliance_info|
        new_compliance_info.country = "United States"
      end

      @product = create(:product, user: @user)
      @installment = create(:installment, seller: @user)
      @bank_account = create(:ach_account_stripe_succeed, user: @user)
    end

    context "when user can be deactivated" do
      it "revokes the user's admin API tokens and leaves other actors' tokens alone" do
        staff = create(:admin_user)
        own_token = create(:admin_api_token, actor_user: @user)
        other_token = create(:admin_api_token, actor_user: staff)

        expect(@user.reload.deactivate!).to be_truthy

        expect(own_token.reload.revoked_at).to be_present
        expect(other_token.reload.revoked_at).to be_nil
      end

      it "deactivates the user" do
        freeze_time do
          delete_at = Time.current

          return_value = @user.reload.deactivate!
          expect(return_value).to be_truthy

          expect(@user.reload.read_attribute(:username)).to be_nil
          expect(@user.deleted_at.to_i).to eq(delete_at.to_i)
          expect(@product.reload.deleted_at.to_i).to eq(delete_at.to_i)
          expect(@installment.reload.deleted_at.to_i).to eq(delete_at.to_i)
          expect(@user.user_compliance_infos.alive).to be_empty
          @user.user_compliance_infos.pluck(:deleted_at).each do |ts|
            expect(ts).to be_within(2.seconds).of(delete_at)
          end
          expect(@bank_account.reload.deleted_at.to_i).to eq(delete_at.to_i)
        end
      end

      it "closes the piracy reports that never went out and keeps every other report" do
        waiting_to_sign = create(:piracy_report, :awaiting_signature, seller: @user)
        signed_not_sent = create(:piracy_report, :signed, seller: @user)
        screening = create(:piracy_report, :screening, seller: @user)
        declined = create(:piracy_report, :screening, seller: @user).tap(&:fail_screening!)
        another_seller = create(:piracy_report, :awaiting_signature)

        expect(@user.reload.deactivate!).to eq(true)

        expect(waiting_to_sign.reload.state).to eq("cancelled")
        expect(signed_not_sent.reload.state).to eq("cancelled")
        expect(screening.reload.state).to eq("cancelled")
        expect(declined.reload.state).to eq("declined")
        expect(another_seller.reload.state).to eq("awaiting_signature")
      end

      it "does not overwrite a decision the agent made while the account was closing" do
        report = create(:piracy_report, :screening, seller: @user)
        # The agent declines the report after the closure pass has read it but before it saves.
        allow_any_instance_of(PiracyReport).to receive(:with_lock).and_wrap_original do |original, *args, &block|
          PiracyReport.where(id: report.id).update_all(state: "declined")
          original.call(*args, &block)
        end

        expect(@user.reload.deactivate!).to eq(true)

        expect(report.reload.state).to eq("declined")
      end

      it "removes a deleted product from invalid profile sections" do
        products_section = create(:seller_profile_products_section, seller: @user, shown_products: [@product.id])
        products_section.update_column(:json_data, products_section.json_data.merge("default_product_sort" => "obsolete"))
        featured_section = create(:seller_profile_featured_product_section, seller: @user, featured_product_id: @product.id)
        featured_section.update_column(:json_data, featured_section.json_data.merge("obsolete" => true))
        expect(products_section.reload).not_to be_valid
        expect(featured_section.reload).not_to be_valid

        expect(@user.reload.deactivate!).to eq(true)
        expect(products_section.reload.shown_products).not_to include(@product.id)
        expect(featured_section.reload.featured_product_id).to be_nil
      end

      it "invalidates all the active sessions" do
        travel_to(DateTime.current) do
          expect do
            @user.deactivate!
          end.to change { @user.reload.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)
        end
      end

      it "revokes the OAuth access of every application, not only the mobile one" do
        oauth_application = create(:oauth_application)
        access_token = create("doorkeeper/access_token", application: oauth_application, resource_owner_id: @user.id, scopes: "view_sales", use_refresh_token: true)
        access_grant = Doorkeeper::AccessGrant.create!(application_id: oauth_application.id, resource_owner_id: @user.id, redirect_uri: oauth_application.redirect_uri,
                                                       expires_in: 1.day.to_i, scopes: "view_sales")
        device_authorization = create(:oauth_device_authorization, oauth_application:, resource_owner: @user, status: OauthDeviceAuthorization::STATUS_APPROVED)
        resource_subscription = create(:resource_subscription, oauth_application:, user: @user)
        other_user_access_token = create("doorkeeper/access_token", application: oauth_application, resource_owner_id: create(:user).id, scopes: "view_sales")

        expect(@user.deactivate!).to eq(true)

        expect(access_token.reload).to be_revoked
        expect(access_grant.reload).to be_revoked
        expect(device_authorization.reload.status).to eq(OauthDeviceAuthorization::STATUS_DENIED)
        expect(resource_subscription.reload).to be_deleted
        expect(other_user_access_token.reload).not_to be_revoked
      end

      it "deletes the account's public media files and purges their blobs from public storage" do
        public_file = PublicFile.new(seller: @user, resource: @user, display_name: "Logo")
        public_file.file.attach(
          io: File.open(Rails.root.join("spec/support/fixtures/smilie.png")),
          filename: "smilie.png",
          content_type: "image/png",
        )
        public_file.save!

        # purge_later enqueues an ActiveStorage job that deletes the blob's bytes from the public
        # bucket — without it the file would keep serving from the CDN after account closure.
        expect_any_instance_of(ActiveStorage::Blob).to receive(:purge_later)

        @user.deactivate!

        expect(public_file.reload).to be_deleted
      end

      it "still purges the remaining public media files when deleting one of them fails" do
        first_file, second_file = 2.times.map do |i|
          public_file = PublicFile.new(seller: @user, resource: @user, display_name: "Logo #{i}")
          public_file.file.attach(
            io: File.open(Rails.root.join("spec/support/fixtures/smilie.png")),
            filename: "smilie-#{i}.png",
            content_type: "image/png",
          )
          public_file.save!
          public_file
        end

        # Simulate a transient failure on the first file: account closure should log it and keep
        # going instead of leaving the second file publicly accessible on a closed account.
        allow_any_instance_of(PublicFile).to receive(:mark_deleted_and_purge_file!).and_wrap_original do |original, *args|
          raise "boom" if original.receiver.id == first_file.id
          original.call(*args)
        end

        expect(@user.deactivate!).to eq(true)

        expect(first_file.reload).not_to be_deleted
        expect(second_file.reload).to be_deleted
      end

      context "when user has a saved credit card" do
        before do
          @credit_card = create(:credit_card, users: [@user])
        end

        it "clears the saved credit card information" do
          expect do
            @user.deactivate!
          end.to change { @user.reload.credit_card }.from(@credit_card).to(nil)
        end
      end

      context "when user has a custom domain" do
        before do
          @custom_domain = create(:custom_domain, user: @user)
        end

        it "marks the custom domain as deleted" do
          expect do
            @user.deactivate!
          end.to change { @custom_domain.reload.deleted_at }.from(nil).to(be_present)
        end

        it "handles deactivation when custom domain is already deleted" do
          @custom_domain.mark_deleted!
          expect { @user.deactivate! }.not_to raise_error
        end
      end

      context "when the user has active subscriptions" do
        let!(:subscription1) { create(:subscription, link: create(:membership_product), user: @user, free_trial_ends_at: 30.days.from_now) }
        let!(:subscription2) { create(:subscription, link: create(:membership_product), user: @user, free_trial_ends_at: 30.days.from_now) }

        it "cancels the active subscriptions" do
          expect do
            @user.deactivate!
          end.to change { @user.subscriptions.active_without_pending_cancel.count }.from(2).to(0)

          [subscription1, subscription2].each do |subscription|
            subscription.reload
            expect(subscription.cancelled_at).to be_present
            expect(subscription.cancelled_by_buyer).to be_truthy
          end
        end
      end

      context "when the user has an installment plan" do
        let(:product) { create(:product, :with_installment_plan) }
        let!(:plan) { create(:installment_plan_purchase, link: product, purchaser: @user).subscription }

        it "ends a plan that is paid in full and keeps access to the product" do
          create_list(:purchase, plan.remaining_charges_count, link: product, subscription: plan, purchaser: @user)

          expect(@user.deactivate!).to eq(true)

          expect(@user.reload).to be_deleted
          expect(plan.reload.ended_at).to be_present
          expect(plan.cancelled_at).to be_nil
          expect(plan.grant_access_to_product?).to eq(true)
        end

        it "refuses the closure while payments are due and changes nothing" do
          expect { @user.deactivate! }.to raise_error(User::UnpaidInstallmentPlanError) { expect(_1.product_name).to eq(product.name) }

          expect(@user.reload).not_to be_deleted
          expect(plan.reload).to be_alive(include_pending_cancellation: false)
        end

        it "closes the account when support has already cancelled the plan" do
          plan.cancel!(by_seller: false, by_admin: true)

          expect(@user.deactivate!).to eq(true)
          expect(plan.reload.ended_at).to be_nil
        end
      end

      context "when the user is a Gumroad-team member" do
        let(:gumroad_account) { create(:user, email: ApplicationMailer::ADMIN_EMAIL) }
        let(:staff_user) { create(:admin_user) }

        it "clears the flag when the member closes their own account" do
          create(:team_membership, user: staff_user, seller: gumroad_account)

          expect(staff_user.deactivate!).to eq(true)

          expect(staff_user.reload).not_to be_is_team_member
        end

        it "clears the flag of the members when the Gumroad account itself is closed" do
          create(:team_membership, user: staff_user, seller: gumroad_account)
          gumroad_account.update!(is_team_member: true)

          expect(gumroad_account.deactivate!).to eq(true)

          expect(gumroad_account.reload).not_to be_is_team_member
          expect(staff_user.reload).not_to be_is_team_member
        end

        it "leaves the flag set when the closed account is not the Gumroad account" do
          create(:team_membership, user: staff_user, seller: @user)

          expect(@user.deactivate!).to eq(true)

          expect(staff_user.reload).to be_is_team_member
        end

        it "closes the account anyway when a member's after_update callback raises" do
          create(:team_membership, user: staff_user, seller: gumroad_account)
          # Any `flags` change fires clear_products_cache, which reaches for a cache/queue that can
          # be down; a raise there must not roll back the closure transaction.
          allow_any_instance_of(User).to receive(:clear_products_cache).and_wrap_original do |original, *args|
            raise "cache backend down" if original.receiver.id == staff_user.id
            original.call(*args)
          end

          expect(gumroad_account.deactivate!).to eq(true)

          expect(staff_user.reload).not_to be_is_team_member
        end
      end
    end

    context "when a record the closure soft-deletes no longer validates" do
      # A validation on a row the closure is deleting can only abort the closure.
      it "closes the account when an alive draft installment's message is empty" do
        @installment.update_columns(message: "<p><br></p>", published_at: nil)
        expect(@installment.reload).to be_invalid

        expect(@user.reload.deactivate!).to eq(true)

        expect(@user.reload).to be_deleted
        expect(@installment.reload).to be_deleted
      end

      it "closes the account when an alive product no longer validates" do
        @product.update_columns(name: nil)
        expect(@product.reload).to be_invalid

        expect(@user.reload.deactivate!).to eq(true)

        expect(@product.reload).to be_deleted
      end

      it "closes the account when an alive bank account no longer validates" do
        @bank_account.update_columns(account_number_last_four: nil)
        expect(@bank_account.reload).to be_invalid

        expect(@user.reload.deactivate!).to eq(true)

        expect(@bank_account.reload).to be_deleted
      end

      it "still raises for an invalid product when Link#delete! is called without validate: false" do
        @product.update_columns(name: nil)

        expect { @product.reload.delete! }.to raise_error(ActiveRecord::RecordInvalid)
      end
    end

    context "when the account owns a product that is purchase-disabled or banned" do
      it "soft-deletes the product and runs its delete! cleanup" do
        disabled = create(:product, user: @user, purchase_disabled_at: Time.current)
        banned = create(:product, user: @user, banned_at: Time.current)
        domain = create(:custom_domain, product: disabled, user: nil)

        expect(@user.reload.deactivate!).to eq(true)

        expect(disabled.reload).to be_deleted
        expect(banned.reload).to be_deleted
        expect(domain.reload).to be_deleted
      end
    end

    context "when user cannot be deactivated" do
      shared_examples "user is not deactivated" do
        before do
          allow(@user).to receive(:deactivate!).and_raise(User::UnpaidBalanceError).and_return(false)
          create(:subscription, link: create(:membership_product), user: @user, free_trial_ends_at: 30.days.from_now)
        end

        it "does not deactivate the user" do
          return_value = nil

          expect do
            return_value = @user.deactivate!
          end.to not_change { @user.reload.last_active_sessions_invalidated_at }
            .and not_change { @user.subscriptions.active_without_pending_cancel.count }

          @user.reload

          expect(return_value).to be_falsey
          expect(@user.read_attribute(:username)).to_not be_nil
          expect(@user.deleted_at).to be_nil
          expect(@product.reload.deleted_at).to be_nil
          expect(@installment.reload.deleted_at).to be_nil
          expect(@user.user_compliance_infos.reload.last.deleted_at).to be_nil
          expect(@bank_account.reload.deleted_at).to be_nil
        end

        context "when user has a saved credit card" do
          before do
            @credit_card = create(:credit_card, users: [@user])
          end

          it "does not clear the saved credit card information" do
            expect do
              @user.deactivate!
            end.to_not change { @user.reload.credit_card }
          end
        end
      end

      context "when user has unpaid balances" do
        before do
          create(:balance, user: @user)
        end

        include_examples "user is not deactivated"
      end

      context "when user has negative balances" do
        before do
          create(:balance, user: @user, amount_cents: -50)
        end

        include_examples "user is not deactivated"
      end

      context "when update! fails" do
        before do
          allow(@user).to receive(:update!).and_return(false)
        end

        include_examples "user is not deactivated"
      end
    end

    it "invalidates all the active sessions" do
      travel_to(DateTime.current) do
        expect do
          @user.deactivate!
        end.to change { @user.reload.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)
      end
    end
  end

  describe "validation" do
    before :each do
      @user = build(:user)
    end

    def sample_string_of_length(n)
      (1..n).map { ("a".."z").to_a.sample }.join
    end

    describe "email_almost_unique" do
      it "tells a signup that the address is held by a deleted account, not that an account exists" do
        create(:user, email: "taken@example.com").update!(deleted_at: Time.current)

        user = build(:user, email: "taken@example.com")

        expect(user).to_not be_valid
        expect(user.errors[:base]).to eq([User::DELETED_ACCOUNT_HOLDS_EMAIL_ERROR])
      end

      it "keeps the generic message when a live account holds the address" do
        create(:user, email: "live@example.com")

        user = build(:user, email: "live@example.com")

        expect(user).to_not be_valid
        expect(user.errors[:base]).to eq(["An account already exists with this email."])
      end

      # The live holder is created FIRST so a predicate that only inspects the first row
      # would report "deleted" and hand the wrong message to someone who really is
      # colliding with a live account. The second holder needs update_columns because
      # the validation under test is what would otherwise refuse to create it.
      it "keeps the generic message when a live and a deleted account both hold the address" do
        create(:user, email: "shared@example.com")
        second = create(:user, email: "other@example.com")
        second.update_columns(email: "shared@example.com", deleted_at: Time.current)
        expect(User.by_email("shared@example.com").order(:id).pluck(:deleted_at).map(&:present?)).to eq([false, true])

        user = build(:user, email: "shared@example.com")

        expect(user).to_not be_valid
        expect(user.errors[:base]).to eq(["An account already exists with this email."])
      end
    end

    describe "google_analytics_id" do
      [
        { id: nil, valid: true },
        { id: "G-1234567", valid: true },
        { id: "G-2910WADW", valid: true },
        { id: "1234143WW", valid: false },
        { id: "G-<script>alert('hello')</script>-12", valid: false },
      ].each do |data|
        it "expects #{data[:id]} to be #{data[:valid] ? 'valid' : 'invalid'}" do
          user = build(:user, google_analytics_id: data[:id])
          expect(user.valid?).to eq(data[:valid])
        end
      end
    end

    describe "facebook_pixel_id" do
      [
        { id: nil, valid: true },
        { id: "1258008389687474", valid: true },
        { id: "1", valid: true },
        { id: "0", valid: false },
        { id: "pixel-123", valid: false },
        { id: "125800838968747412345678901", valid: false },
      ].each do |data|
        it "expects #{data[:id]} to be #{data[:valid] ? 'valid' : 'invalid'}" do
          user = build(:user, facebook_pixel_id: data[:id])
          expect(user.valid?).to eq(data[:valid])
        end
      end

      # The strip must not run on a save that did not touch the id: doing so marks a legacy
      # whitespace-padded value as changed, and the new validation then rejects an unrelated
      # save (payout preferences, display name, ...) for an account that never touched it.
      it "does not block an unrelated save for a legacy whitespace-padded, invalid id" do
        user = create(:user)
        user.update_columns(facebook_pixel_id: " pixel-123 ")
        user.reload

        user.name = "New Name"
        expect(user.save).to eq(true), user.errors.full_messages.inspect
        expect(user.reload.facebook_pixel_id).to eq(" pixel-123 ")
      end

      # Same shape for the colon rule on name: a stored name written before the rule
      # (or before invisible characters were stripped) carries a colon and a no-break
      # space. Normalizing it on a save that never touched the name marked it changed,
      # the colon rule ran, and every save on the account raised: unsubscribing from
      # an email, updating a setting, anything.
      it "does not block an unrelated save for a legacy name with a colon and a no-break space" do
        user = create(:user)
        legacy_name = "Sylvia and Marsha, Best Friends: A Picture Book\u00A0By Joy"
        user.update_columns(name: legacy_name)
        user.reload

        expect(user.update(announcement_notification_enabled: false)).to eq(true), user.errors.full_messages.inspect
        expect(user.reload.name).to eq(legacy_name)
      end
    end

    describe "name" do
      it "is valid if it's blank" do
        @user.name = nil
        expect(@user).to be_valid
      end

      it "is valid if it's normal length" do
        @user.name = sample_string_of_length(25)
        expect(@user).to be_valid
      end

      it "is invalid if too long" do
        @user.name = sample_string_of_length(256)
        expect(@user).to be_invalid
      end

      describe "format" do
        it "is invalid if it contains colon character on create" do
          user = build(:user, name: "John: The Creator")
          expect(user).to be_invalid
          expect(user.errors.messages).to eq(
            name: ["cannot contain colons (:) as it causes email delivery problems. Please remove any colons from your name and try again."],
          )
        end

        it "is invalid if it contains colon character when name is updated" do
          @user.name = "John: The Creator"
          expect(@user).to be_invalid
          expect(@user.errors.messages).to eq(
            name: ["cannot contain colons (:) as it causes email delivery problems. Please remove any colons from your name and try again."],
          )
        end

        it "is valid if colon character exists but name is not changed" do
          user = create(:user, name: "John The Creator")
          user.update_column(:name, "John: The Creator") # Bypass validation to simulate legacy data
          expect(user.reload).to be_valid
        end
      end
    end

    describe "username" do
      it "is valid if it's nil" do
        @user.username = nil
        expect(@user).to be_valid
      end

      it "is gets nilified if it's empty" do
        @user.username = ""
        expect(@user.username).to be_nil

        @user.username = " "
        expect(@user.username).to be_nil
      end

      it "is invalid if username is not unique" do
        @user.username = "gumroad"
        create(:user, username: @user.username)
        expect(@user).to be_invalid
      end

      describe "length" do
        it "is valid if it's 3 or more characters but less than 21 characters" do
          @user.username = sample_string_of_length(rand(3..19))
          expect(@user).to be_valid
        end

        it "is invalid if greater than 20 characters" do
          @user.username = sample_string_of_length(21)
          expect(@user).to be_invalid
        end

        it "is invalid ok if it's less than 3 characters" do
          @user.username = sample_string_of_length(2)
          expect(@user).to be_invalid
        end
      end

      describe "format" do
        it "doesn't allow underscore in usernames" do
          @user.username = "a_aa"
          expect(@user).to be_invalid
        end

        it "doesn't allow hyphens in usernames" do
          @user.username = "a-a"
          expect(@user).to be_invalid
        end

        it "doesn't allow usernames with only numbers" do
          @user.username = "1234"
          expect(@user).to be_invalid
        end

        it "is valid with numbers" do
          @user.username = "abc123"
          expect(@user).to be_valid
        end

        it "is invalid if japanese" do
          @user.username = "日本の"
          expect(@user).to be_invalid
        end

        it "is invalid if caps" do
          @user.username = "LOUDNOISES"
          expect(@user).to be_invalid
        end

        it "is invalid with only numbers" do
          @user.username = "12345"
          expect(@user).to be_invalid
        end

        it "is invalid if it has spaces" do
          @user.username = "a a"
          expect(@user).to be_invalid
        end
      end

      it "is invalid if it's blacklisted" do
        @user.username = DENYLIST.sample
        expect(@user).to be_invalid
      end

      it "is invalid with the reserved \"profile\" username that collides with the /profile route" do
        @user.username = "profile"
        expect(@user).to be_invalid
      end

      describe "validation condition" do
        before do
          @user2 = create(:user)
          @user2.username = "old_style_username"
          @user2.save(validate: false)
        end

        context "when username is of old style and it isn't changed" do
          it "allows saving the user object" do
            @user2.name = "Sample name 123"

            expect(@user2.save).to eq true
          end
        end

        context "when username is changed" do
          it "enforces new username format" do
            @user2.username = "test_123"
            @user2.save

            expect(@user2.errors.full_messages.to_sentence).to include("Username has to contain at least one letter and may only contain lower case letters and numbers.")
          end
        end
      end
    end

    describe "email" do
      it "is invalid if email is required and not present" do
        @user.email = nil
        allow(@user).to receive(:email_required?).and_return(true)
        expect(@user).to be_invalid
      end

      it "is invalid if email is not in email format" do
        @user.email = "invalid"
        expect(@user).to be_invalid
      end

      it "is invalid if email address starts with a ." do
        @user.email = ".blah@blah.com"
        expect(@user).to be_invalid
      end

      it "is invalid if email address has whitespace in it" do
        @user.email = "bla\th@blah.com"
        expect(@user).to be_invalid
      end

      it "is valid if email address is correct" do
        @user.email = "blah@blah.com"
        expect(@user).to be_valid
      end

      it "is valid if email address has a dash" do
        @user.email = "blah-blah@blah.com"
        expect(@user).to be_valid
      end

      it "is valid if email address has an underscore" do
        @user.email = "blah_blah@blah.com"
        expect(@user).to be_valid
      end

      it "is valid if email address domain is IP" do
        @user.email = "blah@[192.0.0.1]"
        expect(@user).to be_valid
      end

      it "is valid if email has 255 characters" do
        @user.email = "a" * 249 + "@b.com"
        expect(@user).to be_valid
      end

      it "is invalid if email has more than 255 characters" do
        @user.email = "a" * 250 + "@b.com"
        expect(@user).to be_invalid
      end
    end

    describe "kindle_email" do
      it "is valid if kindle_email is blank" do
        @user.kindle_email = nil
        expect(@user).to be_valid
        @user.kindle_email = ""
        expect(@user).to be_valid
      end

      it "is invalid if kindle_email is not an email address" do
        @user.kindle_email = "invalid"
        expect(@user).to be_invalid
      end

      it "is invalid if kindle_email address starts with a ." do
        @user.kindle_email = ".blah@kindle.com"
        expect(@user).to be_invalid
      end

      it "is invalid if kindle_email address has whitespace in it" do
        @user.kindle_email = "bla\th@kindle.com"
        expect(@user).to be_invalid
      end

      it "is valid if kindle_email is correct email address but does not end in @kindle.com" do
        @user.kindle_email = "blah@blah.com"
        expect(@user).to be_invalid
      end

      it "is valid if kindle_email is correct" do
        @user.kindle_email = "blah@kindle.com"
        expect(@user).to be_valid
      end

      it "is valid if kindle_email has a dash" do
        @user.kindle_email = "blah-blah@kindle.com"
        expect(@user).to be_valid
      end

      it "is valid if kindle_email has an underscore" do
        @user.kindle_email = "blah_blah@kindle.com"
        expect(@user).to be_valid
      end

      it "is valid if kindle_email uses different cases" do
        @user.kindle_email = "ExAmple123@KINDLE.com"
        expect(@user).to be_valid
      end

      it "is valid if kindle_email does not have more than 255 characters" do
        @user.kindle_email = "a" * 244 + "@kindle.com"
        expect(@user).to be_valid
      end

      it "is invalid if kindle_email has more than 255 characters" do
        @user.kindle_email = "a" * 245 + "@kindle.com"
        expect(@user).to be_invalid
      end
    end

    describe "password" do
      describe "presence" do
        it "is invalid if it is not present and password is required" do
          @user.password = nil
          allow(@user).to receive(:password_required?).and_return(true)
          expect(@user).to be_invalid
        end

        it "is valid if it is not present and password is not required" do
          allow(@user).to receive(:password_required?).and_return(false)
          @user.password = nil
          expect(@user).to be_valid
        end
      end

      describe "confirmation" do
        before :each do
          @user.password = "password"
        end

        it "is invalid if confirmation does not match and password is required" do
          @user.password_confirmation = @user.password + "typo"
          allow(@user).to receive(:password_required?).and_return(true)
          expect(@user).to be_invalid
        end

        it "is valid if confirmation does not match and password is not required" do
          @user.password_confirmation = @user.password + "typo"
          allow(@user).to receive(:password_required?).and_return(false)
          expect(@user).to be_valid
        end
      end

      describe "length" do
        it "is valid if it's 6 or more characters but less than 128 characters" do
          @user.password = sample_string_of_length(rand(6..127))
          expect(@user).to be_valid
        end

        it "is invalid if greater than 128 characters" do
          @user.password = sample_string_of_length(129)
          expect(@user).to be_invalid
        end

        it "is invalid if it's less than 4 characters" do
          @user.password = sample_string_of_length(3)
          expect(@user).to be_invalid
        end
      end
    end

    describe "locale" do
      it "is valid if it's null" do
        @user.locale = nil
        expect(@user).to be_valid
      end

      it "is valid if it's available" do
        @user.locale = "en"
        expect(@user).to be_valid
      end
    end

    describe "currency type" do
      it "is valid if currency type is in valid currencies" do
        @user.currency_type = "usd"
        expect(@user).to be_valid
      end

      it "is invalid if currency type is not in valid currencies" do
        @user.currency_type = "lol"
        expect(@user).to be_invalid
      end
    end

    describe "#subscribe_preview_url" do
      context "when user doesn't have a subscribe preview" do
        it "returns nil" do
          expect(@user.subscribe_preview_url).to eq(nil)
        end
      end

      context "when user has a subscribe preview" do
        before do
          @user_with_preview = create(:user, :with_subscribe_preview)
        end

        it "returns URL to user's subscribe preview" do
          key = @user_with_preview.subscribe_preview.key
          expect(@user_with_preview.subscribe_preview_url).to match("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{key}")
        end
      end
    end

    describe "#resized_avatar_url" do
      context "when user doesn't have an avatar" do
        it "returns URL to default avatar" do
          expect(@user.resized_avatar_url(size: 256)).to eq(ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"))
        end
      end

      context "when user has an avatar" do
        before do
          @user_with_avatar = create(:user, :with_avatar)
        end

        it "returns URL to user's avatar" do
          variant = @user_with_avatar.avatar.variant(resize_to_limit: [256, 256]).processed.key
          expect(@user_with_avatar.resized_avatar_url(size: 256)).to match("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{variant}")
        end
      end

      context "when avatar is attached but file is missing from storage" do
        it "returns URL to default avatar" do
          allow(@user.avatar).to receive(:attached?).and_return(true)
          allow(@user.avatar).to receive(:variant).and_raise(ActiveStorage::FileNotFoundError)

          expect(@user.resized_avatar_url(size: 256)).to eq(ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"))
        end
      end

      context "when temp file is deleted during variant processing" do
        it "returns URL to default avatar" do
          allow(@user.avatar).to receive(:attached?).and_return(true)
          allow(@user.avatar).to receive(:variant).and_raise(Errno::ENOENT, "/tmp/image_processing.png")

          expect(@user.resized_avatar_url(size: 256)).to eq(ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"))
        end
      end

      context "when avatar blob is deleted but attachment record still exists" do
        it "returns URL to default avatar" do
          allow(@user.avatar).to receive(:attached?).and_return(true)
          allow(@user.avatar).to receive(:variant).and_raise(
            ActiveRecord::InvalidForeignKey.new("Mysql2::Error: Cannot add or update a child row: a foreign key constraint fails")
          )

          expect(@user.resized_avatar_url(size: 256)).to eq(ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"))
        end
      end
    end

    describe "avatar_url" do
      it "allows avatar to be nil" do
        expect(@user.avatar.attached?).to be(false)
        expect(@user).to be_valid
      end

      context "when user doesn't have an avatar" do
        it "returns URL to default avatar" do
          expect(@user.avatar_url).to eq(ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"))
        end
      end

      context "when user has an avatar" do
        before do
          @user_with_avatar = create(:user, :with_avatar)
        end

        it "returns URL to user's avatar" do
          variant_key = @user_with_avatar.avatar_variant.key

          expect(@user_with_avatar.reload.avatar_url).to match("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{variant_key}")
        end
      end

      it "validates the uploaded avatar file's extension" do
        user = create(:named_user, :with_avatar)

        expect(user).to be_valid
      end

      it "fails the validation when uploaded profile picture is too heavy" do
        stub_const("User::Validations::MAXIMUM_AVATAR_FILE_SIZE", 2.megabytes)
        blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("error_file.jpeg", "image/jpeg"), filename: "error_file.jpeg")
        @user.avatar.attach(blob)

        @user.validate
        expect(@user.errors[:base]).to eq ["Please upload a profile picture with a size smaller than 2 MB"]
      end

      it "fails the validation when uploaded profile picture is of unsupported filetype" do
        blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("thing.mov", "video/quicktime"), filename: "thing.mov")
        blob.analyze
        @user.avatar.attach(blob)

        @user.validate
        expect(@user.errors[:base]).to eq ["Please upload a profile picture with one of the following extensions: png, jpg, jpeg."]
      end

      it "fails validation when the uploaded profile picture is smaller than 200x200px" do
        blob = ActiveStorage::Blob.create_and_upload!(io: File.open("#{Rails.root}/spec/support/fixtures/test-small.png"), filename: "test-small.png")
        @user.avatar.attach(blob)

        @user.validate
        expect(@user.errors[:base]).to eq ["Please upload a profile picture that is at least 200x200px"]
      end

      it "doesn't fail validation when an existing profile picture is smaller than 200x200px" do
        @user.avatar.attach(io: File.open("#{Rails.root}/spec/support/fixtures/test-small.png"), filename: "test-small.png")

        expect(@user.validate).to eq(true)
        expect(@user.errors[:base]).to be_empty
      end

      it "returns original file url for files with conversion issues" do
        blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
        blob.analyze
        @user.avatar.attach(blob)
        allow(@user.avatar).to receive(:variant).and_raise(MiniMagick::Error)

        expect(@user.avatar_url).to eq(@user.avatar.url)
      end
    end

    describe "account_created_email_domain_is_not_blocked validation" do
      context "when the email domain is blocked" do
        before do
          PlatformBlock.add!(object_type: PlatformBlock::TYPES[:email_domain], object_value: "example.com")
        end

        it "fails the validation" do
          @user.email = "john@example.com"
          expect(@user).to be_invalid

          @user.validate
          expect(@user.errors[:base]).to eq ["Something went wrong."]
        end

        after do
          PlatformBlock.active.find_by(object_value: "example.com").unblock!
        end
      end

      context "when the email domain is not blocked" do
        it "validates the user successfully" do
          expect(PlatformBlock.active.find_by(object_value: "example.com")).to be_nil
          @user.account_created_ip = "example.com"

          expect(@user).to be_valid
        end
      end

      context "when the email is not valid" do
        it "returns is invalid error" do
          @user.email = "john\tdoe@example.com"
          @user.validate
          expect(@user.errors[:email]).to eq ["is invalid"]
        end
      end
    end

    describe "account_created_ip" do
      context "when the IP is blocked" do
        before do
          PlatformBlock.add!(object_type: PlatformBlock::TYPES[:ip_address], object_value: "127.0.0.1", expires_in: 1.hour)
        end

        it "fails the validation" do
          @user.account_created_ip = "127.0.0.1"
          expect(@user).to be_invalid

          @user.validate
          expect(@user.errors[:base]).to eq ["Something went wrong."]
        end

        after do
          PlatformBlock.active.find_by(object_value: "127.0.0.1").unblock!
        end
      end

      context "when the IP is not blocked" do
        it "validates the user successfully" do
          @user.account_created_ip = "127.0.0.1"

          expect(@user).to be_valid
        end
      end

      context "when the IP is not set" do
        it "validates the user successfully" do
          @user.account_created_ip = nil

          expect(@user).to be_valid
        end
      end
    end

    describe "facebook_meta_tag" do
      it "allows facebook_meta_tag to be nil" do
        @user.facebook_meta_tag = nil
        expect(@user).to be_valid
      end

      it "validates facebook_meta_tag length is less than or equal to 100" do
        @user.facebook_meta_tag = '<meta name="facebook-domain-verification" content="y5fgkbh7x91y5tnt6yt3sttk" />'
        expect(@user.facebook_meta_tag.length).to be <= 100
        expect(@user).to be_valid
      end

      it "validates the facebook_meta_tag has the correct format" do
        @user.facebook_meta_tag = '<meta name="facebook-domain-verification" content="y5fgkbh7x91y5tnt6yt3sttk" />'
        expect(@user).to be_valid
      end

      it "fails the validation when facebook_meta_tag is invalid" do
        @user.facebook_meta_tag = '<script>var x = 1</script><meta name="facebook-domain-verification" content="y5fgkbh7x91y5tnt6yt3sttk" />'
        @user.save
        expect(@user).to be_invalid
        expect(@user.errors[:base]).to eq ["Please enter a valid meta tag"]

        @user.facebook_meta_tag = '<meta name="facebook-domain-verification" content=""><script>malicious</script>" />'
        @user.save
        expect(@user).to be_invalid
        expect(@user.errors[:base]).to eq ["Please enter a valid meta tag"]
      end
    end

    describe "google_meta_tag" do
      it "allows google_meta_tag to be nil" do
        @user.google_meta_tag = nil
        expect(@user).to be_valid
      end

      it "accepts the tag Google Search Console hands out" do
        @user.google_meta_tag = '<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />'
        expect(@user.google_meta_tag.length).to be <= 100
        expect(@user).to be_valid
      end

      it "accepts a single-quoted tag" do
        @user.google_meta_tag = "<meta name='google-site-verification' content='Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx' />"
        expect(@user).to be_valid
      end

      it "fails the validation when the name is not google-site-verification" do
        @user.google_meta_tag = '<meta name="facebook-domain-verification" content="y5fgkbh7x91y5tnt6yt3sttk" />'
        expect(@user).not_to be_valid
        expect(@user.errors[:base]).to eq ["Please enter a valid meta tag"]
      end

      it "fails the validation when markup is smuggled around the tag" do
        @user.google_meta_tag = '<script>var x = 1</script><meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />'
        expect(@user).not_to be_valid
        expect(@user.errors[:base]).to eq ["Please enter a valid meta tag"]
      end

      it "validates google_meta_tag length is less than or equal to 100" do
        @user.google_meta_tag = %(<meta name="google-site-verification" content="#{"A" * 60}" />)
        expect(@user.google_meta_tag.length).to be > 100
        expect(@user).not_to be_valid
        expect(@user.errors[:google_meta_tag]).to eq ["is too long (maximum is 100 characters)"]
      end
    end

    describe "reserved domain validation for support_email" do
      it "allows support_email to be nil" do
        @user.support_email = nil
        expect(@user).to be_valid
      end

      it "fails the validation when domain is reserved" do
        @user.support_email = "something@gumroad.com"
        expect(@user).to be_invalid
        expect(@user.errors[:support_email]).to eq ["is reserved"]
      end
    end

    describe "custom_fee_per_thousand" do
      it "allows nil and an integer between 0 and 1000" do
        user = build(:user, custom_fee_per_thousand: nil)
        expect(user).to be_valid

        user.custom_fee_per_thousand = 100.5
        expect(user).to be_invalid
        expect(user.errors[:custom_fee_per_thousand]).to eq ["must be an integer"]

        user.custom_fee_per_thousand = -1
        expect(user).to be_invalid
        expect(user.errors[:custom_fee_per_thousand]).to eq ["must be greater than or equal to 0"]

        user.custom_fee_per_thousand = 1001
        expect(user).to be_invalid
        expect(user.errors[:custom_fee_per_thousand]).to eq ["must be less than or equal to 1000"]

        user.custom_fee_per_thousand = "abc"
        expect(user).to be_invalid
        expect(user.errors[:custom_fee_per_thousand]).to eq ["is not a number"]

        [0, 50, 100, 500, 750, 1000].each do |value|
          user.custom_fee_per_thousand = value
          expect(user).to be_valid
        end
      end
    end
  end

  describe "user roles" do
    it "is considered an affiliate if it is present in the affiliates table" do
      @user = create(:user)
      create(:direct_affiliate, affiliate_user_id: @user.id)

      expect(@user.is_affiliate?).to eq true
    end

    it "is not considered an affiliate if it is not present in the affiliates table" do
      @user = create(:user)

      expect(@user.is_affiliate?).to eq false
    end
  end

  describe "#account_active?" do
    it "returns true for a live user" do
      user = build(:user)

      expect(user.account_active?).to eq true
    end

    it "returns false for a deleted user" do
      user = build(:user, deleted_at: 1.minute.ago)

      expect(user.account_active?).to eq false
    end

    it "returns false for a suspended user" do
      user = create(:user)
      admin = create(:admin_user)
      user.flag_for_fraud!(author_id: admin.id)
      user.suspend_for_fraud!(author_id: admin.id)

      expect(user.account_active?).to eq false
    end
  end

  describe "#user_info" do
    subject(:user_info) { user.user_info(creator) }

    let(:user) { create(:named_user) }
    let(:creator) { create(:named_user) }

    describe "returned keys" do
      it "returns the right top-level keys" do
        expect(user_info.keys).to contain_exactly(*%i[email full_name profile_picture_url shipping_information card admin])
      end

      it "returns the right keys for :shipping_information" do
        expect(user_info[:shipping_information].keys).to contain_exactly(*%i[street_address zip_code state country city])
      end
    end

    it "returns the right values" do
      expect(user_info)
        .to match(
          email: user.form_email,
          full_name: user.name,
          profile_picture_url: user.avatar_url,
          shipping_information: {
            street_address: user.street_address,
            zip_code: user.zip_code,
            state: user.state,
            country: user.country,
            city: user.city
          },
          card: user.credit_card_info(creator),
          admin: user.is_team_member?,
        )
    end
  end

  describe "email" do
    it "does not allow same email address" do
      user = create(:user)
      expect(build(:user, email: user.email).save).to be(false)
    end

    it "does not have unconfirmed_email if all emails have been confirmed" do
      user = create(:user)
      email = "user1234@gumroad.com"
      user.update_attribute(:email, email)

      expect do
        user.confirm
      end.to change { user.unconfirmed_email }.from(email).to(nil)
    end
  end

  describe "append http" do
    it "appends an http to notification_endpoint" do
      user = create(:user)
      user.notification_endpoint = "www.google.com"
      user.save
      user.reload.notification_endpoint = "http://www.google.com"
    end
  end

  describe "valid_password?" do
    it "can check a user's password" do
      user = build(:user, password: "password")
      expect(user).to be_valid_password("password")
      expect(user).to_not be_valid_password("INVALD")
    end

    it "does not log password data when a legacy hash is encountered" do
      user = build(:user, password: "password")
      user.encrypted_password = "sha256$legacy"
      messages = []
      allow(Rails.logger).to receive(:info) { |message| messages << message }

      expect(user.valid_password?("password")).to be(false)

      expect(messages).to include("Account with legacy sha256 password user_id=")
      expect(messages.join("\n")).not_to include(user.encrypted_password, user.email)
    end
  end

  describe "#clear_products_cache" do
    before do
      @user = create(:user)
      @product_1 = create(:product, user: @user)
      @product_2 = create(:product, user: @user, custom_permalink: "blah")
    end

    describe "callback triggering behavior" do
      it "is called automatically after update if any of `User::LINK_PROPERTIES` are changed" do
        expect(@user).to receive(:clear_products_cache)

        @user.facebook_pixel_id = "123"
        @user.save!
      end

      it "isn't called if an attribute not included in `User::LINK_PROPERTIES` is changed" do
        expect(@user).not_to receive(:clear_products_cache)

        @user.email = generate(:email)
        @user.save!
      end
    end

    it "queues product caching invalidation worker for all user products" do
      expect(InvalidateProductCacheWorker).to receive(:perform_bulk).with([[@product_1.id], [@product_2.id]])
      @user.clear_products_cache
    end

    it "reports instead of raising when Redis is unreachable" do
      error = RedisClient::CannotConnectError.new("unreachable")
      allow(InvalidateProductCacheWorker).to receive(:perform_bulk).and_raise(error)
      expect(ErrorNotifier).to receive(:notify).with(error, user_id: @user.id)

      expect { @user.clear_products_cache }.not_to raise_error
    end

    it "keeps the seller's save when the enqueue cannot reach Redis" do
      allow(InvalidateProductCacheWorker).to receive(:perform_bulk).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify)

      @user.update!(name: "Renamed")

      expect(@user.reload.name).to eq("Renamed")
    end

    it "still raises an unrelated error" do
      allow(InvalidateProductCacheWorker).to receive(:perform_bulk).and_raise(NoMethodError)

      expect { @user.clear_products_cache }.to raise_error(NoMethodError)
    end
  end

  describe "#credit_card_info" do
    let(:user) { create(:user) }
    let(:link) { create(:product) }
    let(:credit_card) { create(:credit_card) }

    it "appends zero to date if expiry month is smaller than 10" do
      allow(user).to receive(:credit_card).and_return(credit_card)
      allow(credit_card).to receive(:expiry_month).and_return(9)
      user.credit_card_info(link.user)[:date].first == "0"
    end

    it "doesn't append zero to date if expiry month is not smaller than 10" do
      allow(user).to receive(:credit_card).and_return(credit_card)
      allow(credit_card).to receive(:expiry_month).and_return(10)
      user.credit_card_info(link.user)[:date].first == "1"
    end

    it "returns test credit card if user is the seller" do
      allow(link).to receive(:user).and_return(user)
      expect(user.credit_card_info(link.user)[:credit]).to eq "test"
    end

    it "returns saved credit card if user has saved a credit card" do
      allow(user).to receive(:credit_card).and_return(credit_card)
      expect(user.credit_card_info(link.user)[:credit]).to eq "saved"
    end

    it "returns new credit card if user is not the seller and hasn't saved a credit card" do
      allow(user).to receive(:credit_card).and_return(nil)
      expect(user.credit_card_info(link.user)[:credit]).to eq "new"
    end
  end

  describe "user risk state machine" do
    before do
      @user = create(:user, payment_address: "sameuser@gmail.com", last_sign_in_ip: "10.2.2.2")
      @product_1 = create(:product, user: @user)
      @product_2 = create(:product, user: @user)

      @admin_user = create(:user)
    end

    it "does not suspend the user if the user is verified" do
      @user.update_attribute(:verified, true)
      expect(@user.suspend_for_fraud(author_id: @admin_user.id)).to be(false)
    end

    it "does not flag the user if the user is verified" do
      @user.update_attribute(:verified, true)
      expect(@user.flag_for_fraud(author_id: @admin_user.id)).to be(false)
      expect(@user.flag_for_tos_violation(author_id: @admin_user.id, product_id: @product_1.id)).to be(false)
    end

    it "suspends the user if the user is not verified, and was previously flagged for fraud" do
      @user.flag_for_fraud!(author_id: @admin_user.id)
      expect(@user.suspend_for_fraud!(author_id: @admin_user.id)).to be(true)
    end

    it "suspends the user directly from not_reviewed state" do
      expect(@user.user_risk_state).to eq("not_reviewed")
      expect(@user.suspend_for_fraud!(author_id: @admin_user.id)).to be(true)
      expect(@user.reload.suspended_for_fraud?).to be(true)
    end

    it "suspends the user directly from compliant state" do
      @user.update!(user_risk_state: "compliant")
      expect(@user.suspend_for_tos_violation!(author_id: @admin_user.id)).to be(true)
      expect(@user.reload.suspended_for_tos_violation?).to be(true)
    end

    it "suspends for fraud from flagged_for_tos_violation state" do
      @user.flag_for_tos_violation!(author_id: @admin_user.id, product_id: @product_1.id)
      expect(@user.suspend_for_fraud!(author_id: @admin_user.id)).to be(true)
      expect(@user.reload.suspended_for_fraud?).to be(true)
    end

    it "suspends for tos_violation from flagged_for_fraud state" do
      @user.flag_for_fraud!(author_id: @admin_user.id)
      expect(@user.suspend_for_tos_violation!(author_id: @admin_user.id)).to be(true)
      expect(@user.reload.suspended_for_tos_violation?).to be(true)
    end

    it "is expected to call invalidate_active_sessions! if user is suspended_for_fraud" do
      expect(@user).to receive(:invalidate_active_sessions!)

      @user.flag_for_fraud!(author_id: @admin_user.id)
      @user.suspend_for_fraud!(author_id: @admin_user.id)
    end

    it "is expected to call invalidate_active_sessions! if user is suspended_for_tos_violation" do
      expect(@user).to receive(:invalidate_active_sessions!)

      @user.flag_for_tos_violation(author_id: @admin_user.id, product_id: @product_1.id)
      @user.suspend_for_tos_violation(author_id: @admin_user.id)
    end

    it "blocks seller ip" do
      expect(@user).to receive(:block_seller_ip!)
      @user.flag_for_fraud(author_id: @admin_user.id)
      @user.suspend_for_fraud(author_id: @admin_user.id)
    end

    context "when user has a custom domain" do
      before do
        @custom_domain = create(:custom_domain, user: @user)
      end

      it "marks custom domain as deleted when suspended for fraud" do
        @user.flag_for_fraud!(author_id: @admin_user.id)

        expect do
          @user.suspend_for_fraud!(author_id: @admin_user.id)
        end.to change { @custom_domain.reload.deleted_at }.from(nil).to(be_present)
      end

      it "marks custom domain as deleted when suspended for TOS violation" do
        @user.flag_for_tos_violation!(author_id: @admin_user.id, product_id: @product_1.id)

        expect do
          @user.suspend_for_tos_violation!(author_id: @admin_user.id)
        end.to change { @custom_domain.reload.deleted_at }.from(nil).to(be_present)
      end

      it "handles suspension when custom domain is already deleted" do
        @custom_domain.mark_deleted!
        @user.flag_for_fraud!(author_id: @admin_user.id)

        expect { @user.suspend_for_fraud!(author_id: @admin_user.id) }.not_to raise_error
      end

      it "handles suspension when user has no custom domain" do
        @custom_domain.destroy!
        @user.flag_for_fraud!(author_id: @admin_user.id)

        expect { @user.suspend_for_fraud!(author_id: @admin_user.id) }.not_to raise_error
      end
    end

    it "adds a comment when flagging for TOS violation" do
      expect do
        @user.flag_for_tos_violation!(author_id: @admin_user.id, product_id: @product_1.id)
      end.to change { @product_1.comments.reload.count }.by(1)

      expect(@product_1.comments.last.author_id).to eq(@admin_user.id)
    end

    it "does not add a comment for bulk flagging for TOS violation" do
      expect do
        @user.flag_for_tos_violation!(author_id: @admin_user.id, bulk: true)
      end.to_not change { @product_1.comments.reload.count }
    end



    describe "seller with multiple accounts" do
      before do
        @user_2 = create(:user, payment_address: "sameuser@gmail.com")
        @product_3 = create(:product, user: @user_2)
        @product_4 = create(:product, user: @user_2)
      end

      it "disables all the sellers links if the user is suspended" do
        @user_2.mark_compliant(author_id: @admin_user.id)
        @user_2.flag_for_tos_violation(author_id: @admin_user.id, product_id: @product_3.id)
        @user_2.suspend_for_tos_violation(author_id: @admin_user.id)
        expect(@product_3.reload.banned_at).to_not be(nil)
        expect(@product_4.reload.banned_at).to_not be(nil)

        @user.flag_for_fraud(author_id: @admin_user.id)
        @user.suspend_for_fraud(author_id: @admin_user.id)
        expect(@product_1.reload.banned_at).to_not be(nil)
        expect(@product_2.reload.banned_at).to_not be(nil)
      end

      it "reenables old links if the user is moved to probation" do
        @user_2.mark_compliant(author_id: @admin_user.id)
        @user_2.flag_for_tos_violation(author_id: @admin_user.id, product_id: @product_3.id)
        @user_2.suspend_for_tos_violation(author_id: @admin_user.id)
        expect(@product_3.reload.banned_at).to_not be(nil)
        expect(@product_4.reload.banned_at).to_not be(nil)

        @user.flag_for_fraud(author_id: @admin_user.id)
        @user.suspend_for_fraud(author_id: @admin_user.id)
        expect(@product_1.reload.banned_at).to_not be(nil)
        expect(@product_2.reload.banned_at).to_not be(nil)
        @user.put_on_probation(author_id: @admin_user.id, clear_suspension: true)
        expect(@user.on_probation?).to be(true)
        expect(@product_1.reload.banned_at).to be(nil)
      end

      it "suspends all the others sellers accounts if suspended for fraud", :sidekiq_inline do
        expect(@user).to receive(:suspend_sellers_other_accounts).and_call_original
        user_3 = create(:user, payment_address: "sameuser@gmail.com")
        @user.flag_for_fraud(author_id: @admin_user.id)
        @user.suspend_for_fraud(author_id: @admin_user.id)
        expect(user_3.reload.suspended?).to be(true)
        expect(@user_2.reload.suspended?).to be(true)
        expect(user_3.comments.count).to eq(1)
        expect(@user_2.comments.count).to eq(1)
        expect(@user.reload.comments.count).to eq(2)
      end

      it "does not suspend all the others sellers accounts if suspended for tos violation" do
        @user.flag_for_tos_violation(author_id: @admin_user.id, product_id: @product_1.id)
        @user.suspend_for_tos_violation(author_id: @admin_user.id)
        expect(@user_2.reload.suspended?).to be(false)
      end

      it "re-enables all the sellers related accounts if the seller is marked compliant" do
        # Suspended the way the cascade does it, which is the only case the release side
        # covers — an account suspended on its own merits stays suspended.
        user_3 = create(:user, payment_address: "sameuser@gmail.com")
        user_3.suspend_for_fraud!(author_name: "suspend_sellers_other_accounts", content: "cascade")
        expect(@user).to receive(:enable_sellers_other_accounts).and_call_original
        @user_2.flag_for_fraud(author_id: @admin_user.id)
        @user_2.suspend_for_fraud(author_name: "suspend_sellers_other_accounts", content: "cascade")
        @user.flag_for_fraud(author_id: @admin_user.id)
        @user.suspend_for_fraud(author_id: @admin_user.id)
        expect(@user_2.reload.suspended?).to be(true)
        expect(@user_2.comments.count).to eq(2)
        expect(user_3.reload.suspended?).to be(true)

        @user.mark_compliant(author_id: @admin_user.id, clear_suspension: true)
        expect(user_3.reload.compliant?).to be(true)
        expect(@user_2.reload.compliant?).to be(true)
        expect(user_3.comments.count).to eq(2)
        expect(@user_2.comments.count).to eq(3)
        expect(@user.comments.count).to eq(3)
      end

      it "re-enables all the sellers links if the seller is marked compliant" do
        @user.flag_for_fraud!(author_id: @admin_user.id)
        @user.suspend_for_fraud(author_id: @admin_user.id)
        expect(@product_1.reload.banned_at).to_not be(nil)
        expect(@product_2.reload.banned_at).to_not be(nil)

        @user.mark_compliant(author_id: @admin_user.id, clear_suspension: true)
        expect(@product_1.reload.banned_at).to be(nil)
        expect(@product_2.reload.banned_at).to be(nil)
      end
    end

    context "when suspended user's risk_state is updated" do
      before do
        @user.flag_for_fraud(author_id: @admin_user.id)
        @user.suspend_for_fraud(author_id: @admin_user.id)
        CreateStripeApplePayDomainWorker.jobs.clear
      end

      it "adds user's subdomain to stripe_apple_pay_domains when marked compliant" do
        @user.mark_compliant(author_id: @admin_user.id, clear_suspension: true)
        expect(CreateStripeApplePayDomainWorker).to have_enqueued_sidekiq_job(@user.id)
      end
    end

    describe "#flagged_for_explicit_nsfw?" do
      it "returns true when user is flagged for TOS violation with explicit NSFW reason" do
        @user.update!(tos_violation_reason: Compliance::EXPLICIT_NSFW_TOS_VIOLATION_REASON)
        @user.flag_for_tos_violation!(author_id: @admin_user.id, product_id: @product_1.id, content: "Flagged for policy violation")

        expect(@user.flagged_for_explicit_nsfw?).to be(true)
      end

      it "returns false when user is flagged for TOS violation with different reason" do
        @user.update!(tos_violation_reason: "intellectual property infringement")
        @user.flag_for_tos_violation!(author_id: @admin_user.id, product_id: @product_1.id)

        expect(@user.flagged_for_explicit_nsfw?).to be(false)
      end

      it "returns false when user is not flagged for TOS violation" do
        expect(@user.flagged_for_explicit_nsfw?).to be(false)
      end
    end

    describe "#flag_for_explicit_nsfw_tos_violation!" do
      it "flags user for TOS violation with explicit NSFW reason" do
        expect do
          @user.flag_for_explicit_nsfw_tos_violation!(author_id: @admin_user.id)
        end.to change { @user.reload.user_risk_state }.from("not_reviewed").to("flagged_for_tos_violation")

        expect(@user.tos_violation_reason).to eq(Compliance::EXPLICIT_NSFW_TOS_VIOLATION_REASON)
      end

      it "unpublishes all alive products" do
        expect(@product_1.alive?).to be(true)
        expect(@product_2.alive?).to be(true)

        @user.flag_for_explicit_nsfw_tos_violation!(author_id: @admin_user.id)

        expect(@product_1.reload.alive?).to be(false)
        expect(@product_2.reload.alive?).to be(false)
        expect(@product_1.is_unpublished_by_admin?).to be(true)
        expect(@product_2.is_unpublished_by_admin?).to be(true)
      end

      it "sends flagged for explicit NSFW email" do
        expect do
          @user.flag_for_explicit_nsfw_tos_violation!(author_id: @admin_user.id)
        end.to have_enqueued_mail(ContactingCreatorMailer, :flagged_for_explicit_nsfw_tos_violation).with(@user.id)
      end

      it "adds appropriate comment" do
        expect do
          @user.flag_for_explicit_nsfw_tos_violation!(author_id: @admin_user.id)
        end.to change { @user.comments.count }.by(1)

        comment = @user.comments.last
        expect(comment.content).to include("All products were unpublished because this user was selling prohibited content.")
      end
    end
  end

  describe "purchasing_power_parity_limit" do
    let (:user) { create(:user) }

    describe "attempting to set limit between 1-100" do
      it "does not throw" do
        expect { user.update!(purchasing_power_parity_limit: 40) }.to_not raise_error
      end
    end

    describe "attempting to set limit below 1" do
      it "throws an error" do
        expect { user.update!(purchasing_power_parity_limit: 0) }.to raise_error(ActiveRecord::RecordInvalid)
      end
    end

    describe "attempting to set limit above 100" do
      it "throws an error" do
        expect { user.update!(purchasing_power_parity_limit: 101) }.to raise_error(ActiveRecord::RecordInvalid)
      end
    end
  end

  describe "min_ppp_factor" do
    describe "no limit set" do
      let(:user) { create(:user) }
      it "returns 0" do
        expect(user.min_ppp_factor).to eq(0)
      end
    end

    describe "limit set" do
      let(:user) { create(:user, purchasing_power_parity_limit: 40) }
      it "returns the inverse limit as a decimal percentage" do
        expect(user.min_ppp_factor).to eq(0.6)
      end
    end
  end

  describe "json_data" do
    before do
      @user = create(:user)
    end

    it "is valid with an empty hash" do
      @user.json_data = {}
      expect(@user).to be_valid
    end

    it "understands nil to be an empty hash" do
      @user.json_data = nil
      expect(@user).to be_valid
    end

    it "accepts a key, value pair" do
      @user.json_data[:fizz] = "buzz"
      expect(@user).to be_valid
    end

    it "is still valid when a key is set to an empty value" do
      @user.json_data[:some_key] = nil
      expect(@user).to be_valid
    end

    it "is never anything but a hash" do
      @user.json_data = "some string"
      expect { @user.valid? }.to raise_error("json_data must be a hash")
      @user.json_data = [1, 2, 3, 4]
      expect { @user.valid? }.to raise_error("json_data must be a hash")
    end
  end

  describe "Australia tax period" do
    before do
      @user = create(:user)
    end

    it "supports total sales in Australia tax period" do
      expect(@user).to respond_to(:au_backtax_sales_cents)
      @user.au_backtax_sales_cents = 100_00
      @user.save!
      expect(@user.reload.au_backtax_sales_cents).to eq(100_00)
    end

    it "supports total owed in Australia tax period" do
      expect(@user).to respond_to(:au_backtax_owed_cents)
      @user.au_backtax_owed_cents = 909
      @user.save!
      expect(@user.reload.au_backtax_owed_cents).to eq(909)
    end
  end

  describe "#save_gumroad_day_timezone" do
    let!(:seller) { create(:user) }

    it "does nothing and returns if waive_gumroad_fee_on_new_sales? is false" do
      expect(seller.waive_gumroad_fee_on_new_sales?).to be false
      expect(seller.timezone).to eq("Pacific Time (US & Canada)")
      expect(seller.gumroad_day_timezone).to be nil

      seller.save_gumroad_day_timezone

      expect(seller.reload.gumroad_day_timezone).to be nil
    end

    it "saves the seller's current timezone as gumroad_day_timezone" do
      Feature.activate_user(:waive_gumroad_fee_on_new_sales, seller)
      expect(seller.waive_gumroad_fee_on_new_sales?).to be true

      expect(seller.timezone).to eq("Pacific Time (US & Canada)")
      expect(seller.gumroad_day_timezone).to be nil

      seller.save_gumroad_day_timezone

      expect(seller.reload.gumroad_day_timezone).to eq("Pacific Time (US & Canada)")
    end

    it "does not overwrite the gumroad_day_timezone if it's already set" do
      Feature.activate_user(:waive_gumroad_fee_on_new_sales, seller)
      expect(seller.waive_gumroad_fee_on_new_sales?).to be true

      expect(seller.timezone).to eq("Pacific Time (US & Canada)")
      expect(seller.gumroad_day_timezone).to be nil

      seller.save_gumroad_day_timezone

      expect(seller.reload.gumroad_day_timezone).to eq("Pacific Time (US & Canada)")

      seller.update!(timezone: "Eastern Time (US & Canada)")
      expect(seller.reload.timezone).to eq "Eastern Time (US & Canada)"

      seller.save_gumroad_day_timezone
      expect(seller.reload.gumroad_day_timezone).to eq("Pacific Time (US & Canada)")
    end
  end

  describe "#gumroad_day_saved_fee_cents" do
    it "returns 0 if no new paid sales made by seller on Gumroad Day" do
      seller_with_no_sales = create(:user)
      expect(seller_with_no_sales.gumroad_day_saved_fee_cents).to eq(0)

      seller_with_no_paid_sales = create(:user, gumroad_day_timezone: "Pacific Time (US & Canada)")
      create(:free_purchase,
             link: create(:product, user: seller_with_no_paid_sales),
             created_at: DateTime.new(2024, 4, 4, 12, 0, 0, "-07:00"))
      expect(seller_with_no_paid_sales.gumroad_day_saved_fee_cents).to eq(0)
    end

    it "returns 10% of the new sales volume made by seller on Gumroad Day" do
      seller = create(:user, gumroad_day_timezone: "Pacific Time (US & Canada)")

      membership_product = create(:subscription_product, user: seller)

      # Sales made before Gumroad Day
      create(:purchase,
             price_cents: 100_00,
             link: create(:product, user: seller),
             created_at: DateTime.new(2024, 4, 3, 23, 0, 0, "-07:00"))

      # Gumroad Day sales
      create(:purchase,
             price_cents: 100_00,
             link: create(:product, user: seller),
             created_at: DateTime.new(2024, 4, 4, 1, 0, 0, "-07:00"))
      create(:purchase,
             price_cents: 206_20,
             link: create(:product, user: seller),
             created_at: DateTime.new(2024, 4, 4, 12, 0, 0, "-07:00"))
      create(:membership_purchase,
             price_cents: 100_00,
             subscription: create(:subscription, link: membership_product),
             link: membership_product,
             is_original_subscription_purchase: true,
             created_at: DateTime.new(2024, 4, 4, 1, 0, 0, "-07:00"))
      create(:membership_purchase, # Recurring charge not counted towards saved fee
             price_cents: 100_00,
             subscription: Subscription.last,
             link: membership_product,
             is_original_subscription_purchase: false,
             created_at: DateTime.new(2024, 4, 4, 23, 0, 0, "-07:00"))

      # Sales made after Gumroad Day
      create(:purchase,
             price_cents: 100_00,
             link: create(:product, user: seller),
             created_at: DateTime.new(2024, 4, 5, 1, 0, 0, "-07:00"))

      expect(seller.gumroad_day_saved_fee_cents).to eq(40_62)
    end
  end

  describe "#gumroad_day_saved_fee_amount" do
    it "returns nil if gumroad_day_saved_fee_cents is 0" do
      seller_with_no_sales = create(:user)
      expect(seller_with_no_sales.gumroad_day_saved_fee_cents).to eq(0)
      expect(seller_with_no_sales.gumroad_day_saved_fee_amount).to be nil

      seller_with_no_paid_sales = create(:user, gumroad_day_timezone: "Pacific Time (US & Canada)")
      create(:free_purchase,
             link: create(:product, user: seller_with_no_paid_sales),
             created_at: DateTime.new(2024, 4, 4, 12, 0, 0, "-07:00"))
      expect(seller_with_no_paid_sales.gumroad_day_saved_fee_cents).to eq(0)
      expect(seller_with_no_paid_sales.gumroad_day_saved_fee_amount).to be nil
    end

    it "returns formatted amount for gumroad_day_saved_fee_cents" do
      allow_any_instance_of(User).to receive(:gumroad_day_saved_fee_cents).and_return(4062)

      seller = create(:user, gumroad_day_timezone: "Pacific Time (US & Canada)")
      expect(seller.gumroad_day_saved_fee_cents).to eq(4062)
      expect(seller.gumroad_day_saved_fee_amount).to eq("$40.62")
    end
  end

  describe "name_or_username" do
    let(:user) { create(:user, name: "Katsuya Noguchi", username: "katsuya") }

    it "returns name if name and username is present" do
      expect(user.name_or_username).to eq user.name
    end

    it "returns name if name is present but username is not" do
      user.username = nil
      expect(user.name_or_username).to eq user.name
    end

    it "returns username if username is present but name is not" do
      user.name = nil
      expect(user.name_or_username).to eq user.username
    end
  end

  describe "has_workflows" do
    before do
      @user = create(:user)
      @product = create(:product, user: @user)
    end

    it "returns true if user has seller workflows" do
      create(:workflow, seller: @user, published_at: 1.day.ago)
      expect(@user.has_workflows?).to be(true)
    end

    it "returns true if user has product workflows" do
      create(:workflow, seller: @user, link: @product, published_at: 1.day.ago)
      expect(@user.has_workflows?).to be(true)
    end

    it "returns false if user has no workflows" do
      expect(@user.has_workflows?).to be(false)
    end
  end

  describe "#pay_with_paypal_enabled?" do
    let(:user) { create(:user) }

    context "when a merchant account is connected" do
      before do
        user.check_merchant_account_is_linked = true
        user.save
        create(:user_compliance_info, user:)
        @merchant_account = create(:merchant_account_paypal, user:)
      end

      it "returns true" do
        expect(user.pay_with_paypal_enabled?).to be(true)
      end

      it "returns false if disabled via feature flag" do
        user.update!(disable_paypal_sales: true)

        expect(user.pay_with_paypal_enabled?).to be(false)

        user.update!(disable_paypal_sales: false)

        expect(user.pay_with_paypal_enabled?).to be(true)
      end
    end

    context "when a merchant account is not connected" do
      before do
        Feature.deactivate(:disable_braintree_sales)
      end

      it "returns true for non-complaint user" do
        expect(user.alive_user_compliance_info).to be_nil
        expect(user.pay_with_paypal_enabled?).to be(true)
      end

      it "returns true for user in un-supported Paypal Connect country" do
        create(:user_compliance_info, user:, country: "India")
        expect(user.pay_with_paypal_enabled?).to be(true)
      end

      it "returns false for user in supported country" do
        create(:user_compliance_info, user:)
        expect(user.pay_with_paypal_enabled?).to be(false)
      end

      it "returns false if disabled via feature flag" do
        create(:user_compliance_info, user:, country: "India")

        user.update!(disable_paypal_sales: true)

        expect(user.pay_with_paypal_enabled?).to be(false)

        user.update!(disable_paypal_sales: false)

        expect(user.pay_with_paypal_enabled?).to be(true)
      end
    end
  end

  describe "#pay_with_card_enabled?" do
    let(:user) { create(:user) }

    context "when a merchant account is not connected" do
      it "returns true" do
        expect(user.pay_with_card_enabled?).to be(true)
      end
    end

    context "when a merchant account is connected" do
      before do
        user.check_merchant_account_is_linked = true
        user.save!

        @merchant_account = create(:merchant_account, user:)
      end

      context "when an active merchant account record exists" do
        it "returns true" do
          expect(user.pay_with_card_enabled?).to be(true)
        end
      end

      context "when no active merchant account record exists" do
        before do
          @merchant_account.mark_deleted!
        end

        it "returns false" do
          expect(user.pay_with_card_enabled?).to be(false)
        end
      end
    end
  end

  describe "#requires_credit_card?" do
    let(:user) { create(:user) }

    it "returns true if user has an active subscription" do
      subscription = create(:subscription, user:)
      create(:purchase, subscription:, is_original_subscription_purchase: true, purchaser: user)
      expect(user.reload.requires_credit_card?).to be(true)

      subscription.cancel_effective_immediately!
      expect(user.requires_credit_card?).to be(false)
    end

    it "returns true if user has an active preorder authorization" do
      preorder_purchase = create(:preorder_authorization_purchase, purchaser: user)
      expect(user.reload.requires_credit_card?).to be(true)

      preorder_purchase.mark_preorder_concluded_successfully!
      expect(user.requires_credit_card?).to be(false)
    end

    it "returns false if user has no active subscription or preorder authorization" do
      expect(user.requires_credit_card?).to be(false)
    end

    it "returns false if the user only has free subscriptions" do
      product = create(:product, price_cents: 0)
      subscription = create(:subscription, user:, link: product)
      create(:purchase, subscription:, link: product, is_original_subscription_purchase: true, purchaser: user)
      expect(user.reload.requires_credit_card?).to be(false)

      subscription.cancel_effective_immediately!
      expect(user.requires_credit_card?).to be(false)
    end

    it "returns false if the user only has test subscriptions" do
      subscription = create(:subscription, user:)
      create(:test_purchase, subscription:, is_original_subscription_purchase: true, purchaser: user)
      expect(user.reload.requires_credit_card?).to be(false)
    end
  end

  describe "#alive_product_files_excluding_product" do
    before do
      s3_file_url = ->(suffix) { "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/manual-#{suffix}.pdf" }

      @user1 = create(:user)
      @product1 = create(:product, user: @user1)
      @product_file1 = create(:product_file, link: @product1, url: s3_file_url[1])
      @product_file2 = create(:product_file, link: @product1, url: s3_file_url[2])
      @product_file3 = create(:product_file, link: @product1, url: s3_file_url[3])

      @product2 = create(:product, user: @user1)
      @product_file4 = create(:product_file, link: @product2, url: s3_file_url[4])
      @product_file5 = create(:product_file, link: @product2, url: s3_file_url[5])

      @product3 = create(:product, user: @user1)
      @product_file6 = create(:product_file, link: @product3, url: s3_file_url[6])
      @product_file7 = create(:product_file, link: @product3, url: s3_file_url[7])
      @product_file8 = create(:product_file, link: @product3, url: @product_file5.url)
      @product_file9 = create(:product_file, link: @product3, url: s3_file_url[9])
      @product_file10 = create(:product_file, link: @product3, url: s3_file_url[10])

      create(:product_with_files) # Product belonging to another user
    end

    it "only returns alive product files from alive products" do
      @product3.mark_deleted!
      @product_file3.mark_deleted!

      expect(@user1.alive_product_files_excluding_product.to_a).to(
        eq([@product_file1, @product_file2, @product_file4, @product_file5].sort_by(&:created_at))
      )
    end

    it "only returns alive product files from alive products excluding product files with the passed product id" do
      @product1.mark_deleted!
      @product_file9.mark_deleted!

      expect(@user1.alive_product_files_excluding_product(product_id_to_exclude: @product2.id).to_a).to(
        match_array([@product_file6, @product_file7, @product_file10])
      )
    end

    it "doesn't return duplicate product files with same url" do
      [@product_file2, @product_file5, @product_file9, @product_file10].each do |product_file|
        product_file.url = @product_file1.url
        product_file.save!
      end

      expect(@user1.alive_product_files_excluding_product.to_a).to(
        match_array([@product_file1, @product_file3, @product_file4, @product_file6, @product_file7, @product_file8])
      )
    end
  end

  describe "#alive_product_files_preferred_for_product" do
    let(:user) { create(:user) }
    let(:product) { create(:product_with_pdf_file, user:) }
    let(:another_product) { create(:product, user:) }
    let!(:another_user_product) { create(:product_with_video_file) }

    it "returns alive product files that are unique by `url` even if there are no product files associated with the specified product" do
      product.product_files.alive.each(&:mark_deleted!)
      duplicate_file_url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/pencil.png"
      another_product_file = create(:product_file, link: another_product, url: duplicate_file_url)
      another_product.product_files << another_product_file
      create(:product_file, link: create(:product, user:), url: duplicate_file_url)

      expect(user.alive_product_files_preferred_for_product(product)).to eq([another_product_file])
    end

    it "returns alive product files associated with the specified product even if it not published" do
      product.update!(purchase_disabled_at: Time.current)
      product_file = product.product_files.alive.first
      another_product_file = create(:product_file, link: another_product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/pencil.png")
      another_product.product_files << another_product_file

      expect(product.alive?).to eq(false)
      expect(user.alive_product_files_preferred_for_product(product)).to match_array([product_file, another_product_file])
    end

    it "does not include duplicate product files and prefers those product files among the duplicates that belong to the specified product" do
      product_file = product.product_files.alive.first
      duplicate_file_url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/pencil.png"
      another_duplicate_file_url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/logo.png"
      _another_product_file1 = create(:product_file, link: another_product, url: duplicate_file_url)
      duplicate_product_file = create(:product_file, link: product, url: duplicate_file_url)
      another_product_file2 = create(:product_file, link: another_product, url: another_duplicate_file_url)
      _yet_another_product_file = create(:product_file, link: create(:product, user:), url: another_duplicate_file_url)

      expect(user.alive_product_files_preferred_for_product(product)).to match_array([product_file, duplicate_product_file, another_product_file2])
    end
  end

  describe "stripped_fields" do
    it "strips facebook_meta_tag" do
      user = create(:user, facebook_meta_tag: '  <meta name="facebook-domain-verification" content="d7h0sdcqc7pkv613s1zc6j0oel" />  ')
      expect(user.facebook_meta_tag).to eq '<meta name="facebook-domain-verification" content="d7h0sdcqc7pkv613s1zc6j0oel" />'
    end

    it "strips google_meta_tag" do
      user = create(:user, google_meta_tag: '  <meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />  ')
      expect(user.google_meta_tag).to eq '<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />'
    end

    it "strips google_analytics_id" do
      user = create(:user, google_analytics_id: " G-12345678 ")
      expect(user.google_analytics_id).to eq "G-12345678"
    end

    it "strips name" do
      user = create(:user, name: " Sally Smith ")
      expect(user.name).to eq "Sally Smith"
    end

    it "strips username and still allows it to be reset to nil" do
      user = create(:user, username: " sallysmith ")
      expect(user.username).to eq "sallysmith"
      user.update!(username: nil)
      expect(user.username).to eq user.external_id
      expect(user.read_attribute(:username)).to eq nil
    end

    it "strips email" do
      user = create(:user, email: " user@example.com ")
      expect(user.email).to eq "user@example.com"
      user.email = ""
      user.validate
      expect(user.email).to eq nil
    end

    it "strips support_email" do
      user = create(:user, support_email: " user@example.com ")
      expect(user.support_email).to eq "user@example.com"
      user.update!(support_email: "")
      expect(user.support_email).to eq nil
    end
  end

  describe "#move_purchases_to_new_email" do
    it "runs after 'email' is updated and schedules an update job" do
      user = create(:user)
      create(:purchase, email: "old@gmail.com", purchaser: user)

      user.update!(email: "new@gmail.com")

      expect(user).to receive(:move_purchases_to_new_email).and_call_original

      user.confirm

      expect(UpdatePurchaseEmailToMatchAccountWorker).to have_enqueued_sidekiq_job(user.id)
    end
  end

  describe "#after_confirmation" do
    it "attaches guest purchases made with the confirmed email" do
      user = create(:unconfirmed_user)
      guest_purchase = create(:purchase, email: user.email)
      other_buyer_purchase = create(:purchase, email: user.email, purchaser: create(:user))

      user.confirm
      expect(AttachPastPurchasesToUserWorker).to have_enqueued_sidekiq_job(user.id, user.email)
      AttachPastPurchasesToUserWorker.drain

      expect(guest_purchase.reload.purchaser).to eq(user)
      expect(other_buyer_purchase.reload.purchaser).not_to eq(user)
    end

    it "attaches guest purchases made with the new address only when a changed email is reconfirmed" do
      user = create(:user, email: "old@example.com")
      guest_purchase = create(:purchase, email: "new@example.com", purchaser: nil)

      user.update!(email: "new@example.com")
      expect(user.reload.unconfirmed_email).to eq("new@example.com")
      expect(AttachPastPurchasesToUserWorker).not_to have_enqueued_sidekiq_job(user.id, "new@example.com")

      user.confirm
      expect(AttachPastPurchasesToUserWorker).to have_enqueued_sidekiq_job(user.id, "new@example.com")
      AttachPastPurchasesToUserWorker.drain

      expect(guest_purchase.reload.purchaser).to eq(user)
    end

    [false, true].each do |affiliate_requests_processed|
      it "clears the reset token before queuing the attach job when the account's stored data no longer passes validation (affiliate requests processed: #{affiliate_requests_processed})" do
        user = create(:unconfirmed_user, pre_signup_affiliate_request_processed: affiliate_requests_processed)
        user.update_column(:payment_address, "not-an-email")
        user.send_reset_password_instructions
        expect(user.reload.reset_password_token).to be_present
        guest_purchase = create(:purchase, email: user.email, purchaser: nil)
        token_when_queued = :not_queued
        allow(AttachPastPurchasesToUserWorker).to receive(:perform_async).and_wrap_original do |original, *args|
          token_when_queued = User.find(user.id).reset_password_token
          original.call(*args)
        end

        user.confirm

        expect(user.reload).to be_confirmed
        expect(user.pre_signup_affiliate_request_processed).to be(true)
        expect(user.reset_password_token).to be_nil
        expect(user.reset_password_sent_at).to be_nil
        expect(token_when_queued).to be_nil
        AttachPastPurchasesToUserWorker.drain
        expect(guest_purchase.reload.purchaser).to eq(user)
      end
    end
  end

  describe "#update_alive_cart_email" do
    it "syncs the cart email to the user's new email when user email is updated" do
      user = create(:user, email: "old@example.com")
      cart = create(:cart, user:, email: "old@example.com")

      expect(cart.reload.email).to eq("old@example.com")

      user.update!(email: "new@example.com")

      expect(user).to receive(:update_alive_cart_email).and_call_original

      user.confirm

      expect(cart.reload.email).to eq("new@example.com")
    end
  end

  describe "#make_affiliate_of_the_matching_approved_affiliate_requests" do
    let(:requester_email) { "requester@example.com" }
    let!(:approved_affiliate_request_one) { create(:affiliate_request, email: requester_email, state: :approved) }
    let(:user) { create(:unconfirmed_user, unconfirmed_email: requester_email) }

    context "when user signs up and confirms using the same email address which was provided while applying to be an affiliate of a creator" do
      context "when this is the first time we are processing the user's pre-signup approved affiliate request" do
        it "makes the user an affiliate of the matching approved affiliate requests" do
          expect_any_instance_of(AffiliateRequest).to receive(:make_requester_an_affiliate!).and_call_original

          expect do
            user.confirm
          end.to change { user.pre_signup_affiliate_request_processed? }.from(false).to(true)
        end
      end

      context "when the user's pre-signup approved affiliate request has been already processed and the user has confirmed their account again after changing their email" do
        before do
          user.update!(pre_signup_affiliate_request_processed: true)
        end

        it "does not process the user's pre-signup approved affiliate request again" do
          expect_any_instance_of(AffiliateRequest).to_not receive(:make_requester_an_affiliate!)

          expect do
            user.confirm
          end.to_not change { user.pre_signup_affiliate_request_processed? }
        end
      end
    end

    it "leaves out a request for one product, which its approval already settled" do
      product = create(:product)
      approved_affiliate_request_one.update!(seller: product.user, requester: create(:user), product:, affiliate_basis_points: 3000)

      expect { user.confirm }.not_to change(DirectAffiliate, :count)
    end

    context "when there are no approved affiliate requests matching the email of the confirmed user" do
      it "does nothing" do
        expect_any_instance_of(AffiliateRequest).to_not receive(:make_requester_an_affiliate!)

        create(:unconfirmed_user).confirm
      end
    end
  end

  describe "#timezone_id" do
    it "returns matching TZ database name" do
      expect(build(:user, timezone: "Pacific Time (US & Canada)").timezone_id).to eq("America/Los_Angeles")
      expect(build(:user, timezone: "London").timezone_id).to eq("Europe/London")
    end
  end

  describe "#timezone_formatted_offset" do
    it "returns matching UTC offset" do
      expect(build(:user, timezone: "Pacific Time (US & Canada)").timezone_formatted_offset).to eq("-08:00")
      expect(build(:user, timezone: "London").timezone_formatted_offset).to eq("+00:00")
    end
  end

  describe "#supports_card?" do
    before do
      @creator = create(:user)
    end

    context "creator supports native paypal payments" do
      before do
        create(:merchant_account_paypal, user: @creator, charge_processor_merchant_id: "CJS32DZ7NDN5L", currency: "gbp")
      end

      it "returns true if card processor is nil" do
        new_card = CreditCard.new_card_info
        expect(@creator.supports_card?(new_card)).to be true

        test_card = CreditCard.test_card_info
        expect(@creator.supports_card?(test_card)).to be true
      end

      it "returns true if card processor is stripe" do
        stripe_card = create(:credit_card)
        expect(@creator.supports_card?(stripe_card.as_json)).to be true
      end

      it "returns false if card processor is braintree" do
        braintree_paypal_card = create(:credit_card, chargeable: create(:paypal_chargeable))
        expect(@creator.supports_card?(braintree_paypal_card.as_json)).to be false
      end

      it "returns true if card processor is paypal" do
        native_paypal_card = create(:credit_card, chargeable: create(:native_paypal_chargeable))
        expect(@creator.supports_card?(native_paypal_card.as_json)).to be true
      end
    end

    context "creator doesn't support native paypal payments" do
      it "returns true if card processor is nil" do
        new_card = CreditCard.new_card_info
        expect(@creator.supports_card?(new_card)).to be true

        test_card = CreditCard.test_card_info
        expect(@creator.supports_card?(test_card)).to be true
      end

      it "returns true if card processor is stripe" do
        stripe_card = create(:credit_card)
        expect(@creator.supports_card?(stripe_card.as_json)).to be true
      end

      it "returns true if card processor is braintree" do
        braintree_paypal_card = create(:credit_card, chargeable: create(:paypal_chargeable))
        expect(@creator.supports_card?(braintree_paypal_card.as_json)).to be true
      end

      it "returns false if card processor is paypal" do
        native_paypal_card = create(:credit_card, chargeable: create(:native_paypal_chargeable))
        expect(@creator.supports_card?(native_paypal_card.as_json)).to be false
      end
    end
  end

  describe "#merchant_account_currency" do
    it "returns the currency of merchant account for given charge processor" do
      creator = create(:user)
      create(:merchant_account_paypal, user: creator, currency: "gbp")
      create(:merchant_account, user: creator, currency: "usd")

      expect(creator.merchant_account_currency(StripeChargeProcessor.charge_processor_id)).to eq("USD")
      expect(creator.merchant_account_currency(PaypalChargeProcessor.charge_processor_id)).to eq("GBP")
    end
  end

  describe "#paypal_disconnect_allowed?" do
    it "returns true if creator has no pending preorders or active subscribers using paypal direct payments, else false" do
      creator = create(:user)

      allow_any_instance_of(User).to receive(:active_subscribers?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(false)
      allow_any_instance_of(User).to receive(:active_preorders?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(false)
      expect(creator.paypal_disconnect_allowed?).to be(true)

      allow_any_instance_of(User).to receive(:active_subscribers?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(true)
      allow_any_instance_of(User).to receive(:active_preorders?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(false)
      expect(creator.paypal_disconnect_allowed?).to be(false)

      allow_any_instance_of(User).to receive(:active_subscribers?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(false)
      allow_any_instance_of(User).to receive(:active_preorders?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(true)
      expect(creator.paypal_disconnect_allowed?).to be(false)

      allow_any_instance_of(User).to receive(:active_subscribers?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(true)
      allow_any_instance_of(User).to receive(:active_preorders?).with(charge_processor_id: PaypalChargeProcessor.charge_processor_id).and_return(true)
      expect(creator.paypal_disconnect_allowed?).to be(false)
    end
  end

  describe "#paypal_disconnect_removes_payout_rail?" do
    it "returns true when the connected PayPal account is the seller's only payout method" do
      creator = create(:user, payment_address: nil)
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)

      expect(creator.reload.paypal_disconnect_removes_payout_rail?).to be(true)
    end

    it "returns false when no PayPal account is connected" do
      expect(create(:user, payment_address: nil).paypal_disconnect_removes_payout_rail?).to be(false)
    end

    it "returns false when the seller has a PayPal payout email saved" do
      creator = create(:user, payment_address: "payouts@example.com")
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)

      expect(creator.reload.paypal_disconnect_removes_payout_rail?).to be(false)
    end

    it "returns false when the seller has a bank account" do
      creator = create(:user, payment_address: nil)
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)
      create(:ach_account, user: creator)

      expect(creator.reload.paypal_disconnect_removes_payout_rail?).to be(false)
    end

    it "returns false when the seller has a Stripe Connect account" do
      creator = create(:user, payment_address: nil)
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)
      create(:merchant_account_stripe_connect, user: creator)
      allow(creator).to receive(:merchant_migration_enabled?).and_return(true)

      expect(creator.paypal_disconnect_removes_payout_rail?).to be(false)
    end
  end

  describe "#paypal_disconnect_blocks_publishing?" do
    it "returns true when the connected PayPal account is also the only thing letting them publish" do
      creator = create(:user, payment_address: nil)
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)

      expect(creator.reload.paypal_disconnect_blocks_publishing?).to be(true)
    end

    it "returns false when the seller has a Gumroad-managed Stripe account, which still allows publishing" do
      creator = create(:user, payment_address: nil)
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)
      create(:merchant_account, user: creator)

      expect(creator.reload.paypal_disconnect_removes_payout_rail?).to be(true)
      expect(creator.paypal_disconnect_blocks_publishing?).to be(false)
    end

    it "returns false when the payout rail is not at risk in the first place" do
      creator = create(:user, payment_address: "payouts@example.com")
      create(:merchant_account_paypal, user: creator, charge_processor_verified_at: Time.current)

      expect(creator.reload.paypal_disconnect_blocks_publishing?).to be(false)
    end
  end

  describe "#stripe_account" do
    it "returns the custom stripe connect account which is managed by gumroad if present" do
      creator = create(:user)

      expect(creator.stripe_account).to be nil

      create(:merchant_account_stripe_connect, user: creator)
      expect(creator.stripe_account).to be nil

      stripe_account = create(:merchant_account_stripe, user: creator)
      expect(creator.stripe_account).to eq stripe_account
    end
  end

  describe "#stripe_connect_account" do
    it "returns creator's own standard stripe connect account if present" do
      creator = create(:user)

      expect(creator.stripe_connect_account).to be nil

      create(:merchant_account_stripe, user: creator)
      expect(creator.stripe_connect_account).to be nil

      stripe_connect_account = create(:merchant_account_stripe_connect, user: creator)
      expect(creator.stripe_connect_account).to eq stripe_connect_account
    end
  end

  describe "#invalidate_active_sessions!" do
    let(:user) { create(:user) }
    let(:oauth_application) { create(:oauth_application, uid: OauthApplication::MOBILE_API_OAUTH_APPLICATION_UID) }
    let!(:active_access_token_one) { create("doorkeeper/access_token", application: oauth_application, resource_owner_id: user.id, scopes: "mobile_api") }
    let!(:active_access_token_two) { create("doorkeeper/access_token", application: oauth_application, resource_owner_id: user.id, scopes: "mobile_api") }
    let!(:active_access_token_of_another_user) { create("doorkeeper/access_token", application: oauth_application, scopes: "mobile_api") }

    it "invalidates all active sessions of the user and revokes active access tokens that are used to authorize the user in the mobile application" do
      expect(OauthApplication.where(uid: OauthApplication::LEGACY_MOBILE_API_OAUTH_APPLICATION_UID)).not_to exist

      travel_to(DateTime.current) do
        expect do
          user.invalidate_active_sessions!
        end.to change { user.reload.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)
         .and change { active_access_token_one.reload.revoked_at }.from(nil).to(DateTime.current)
         .and change { active_access_token_two.reload.revoked_at }.from(nil).to(DateTime.current)

        expect(active_access_token_of_another_user.reload.revoked_at).to be_nil
      end
    end

    context "when the user also signed in through the legacy mobile application" do
      let(:legacy_oauth_application) { create(:oauth_application, uid: OauthApplication::LEGACY_MOBILE_API_OAUTH_APPLICATION_UID) }
      let!(:legacy_access_token) { create("doorkeeper/access_token", application: legacy_oauth_application, resource_owner_id: user.id, scopes: "mobile_api creator_api") }
      let!(:legacy_access_token_of_another_user) { create("doorkeeper/access_token", application: legacy_oauth_application, scopes: "mobile_api creator_api") }
      let!(:third_party_access_token) { create("doorkeeper/access_token", application: create(:oauth_application, scopes: "mobile_api"), resource_owner_id: user.id, scopes: "mobile_api") }

      it "revokes the user's tokens for both mobile applications and leaves other applications and users alone" do
        travel_to(DateTime.current) do
          expect do
            user.invalidate_active_sessions!
          end.to change { legacy_access_token.reload.revoked_at }.from(nil).to(DateTime.current)
           .and change { active_access_token_one.reload.revoked_at }.from(nil).to(DateTime.current)

          expect(legacy_access_token_of_another_user.reload.revoked_at).to be_nil
          expect(active_access_token_of_another_user.reload.revoked_at).to be_nil
          expect(third_party_access_token.reload.revoked_at).to be_nil
        end
      end
    end

    context "when only the legacy mobile application has a record" do
      let(:oauth_application) { create(:oauth_application, uid: OauthApplication::LEGACY_MOBILE_API_OAUTH_APPLICATION_UID) }

      it "revokes the user's legacy mobile application tokens" do
        expect(OauthApplication.where(uid: OauthApplication::MOBILE_API_OAUTH_APPLICATION_UID)).not_to exist

        user.invalidate_active_sessions!

        expect(active_access_token_one.reload.revoked_at).to be_present
        expect(active_access_token_two.reload.revoked_at).to be_present
        expect(active_access_token_of_another_user.reload.revoked_at).to be_nil
      end
    end

    it "denies approved device authorizations for the mobile application" do
      device_authorization = create(
        :oauth_device_authorization,
        oauth_application:,
        resource_owner: user,
        status: OauthDeviceAuthorization::STATUS_APPROVED
      )

      user.invalidate_active_sessions!

      expect(device_authorization.reload).to have_attributes(
        status: OauthDeviceAuthorization::STATUS_DENIED,
        denied_at: be_present,
        access_token: nil
      )
    end
  end

  describe "#invalidate_browser_sessions!" do
    let(:user) { create(:user) }
    let(:oauth_application) { create(:oauth_application, uid: OauthApplication::MOBILE_API_OAUTH_APPLICATION_UID) }
    let!(:active_access_token) { create("doorkeeper/access_token", application: oauth_application, resource_owner_id: user.id, scopes: "mobile_api") }

    it "updates the timestamp without revoking mobile access tokens" do
      travel_to(DateTime.current) do
        expect do
          user.invalidate_browser_sessions!
        end.to change { user.reload.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)
         .and not_change { active_access_token.reload.revoked_at }
      end
    end

    it "updates the timestamp when the stored data no longer passes validation" do
      user.update_column(:payment_address, "not-an-email")

      freeze_time do
        user.invalidate_browser_sessions!

        expect(user.reload.last_active_sessions_invalidated_at).to eq(DateTime.current)
      end
    end
  end

  describe "#init_default_notification_settings" do
    it "sets default notification settings for new users" do
      user = User.new

      %i{enable_payment_email enable_payment_push_notification enable_free_downloads_email enable_free_downloads_push_notification enable_recurring_subscription_charge_email enable_recurring_subscription_charge_push_notification}.each do |notification_key|
        expect(user.public_send(notification_key)).to be(false)
      end

      user = create(:user)

      # Enabled by default
      %i{enable_payment_email enable_payment_push_notification enable_free_downloads_email enable_free_downloads_push_notification}.each do |notification_key|
        expect(user.public_send(notification_key)).to be(true)
      end

      # Disabled by default
      %i{enable_recurring_subscription_charge_email enable_recurring_subscription_charge_push_notification}.each do |notification_key|
        expect(user.public_send(notification_key)).to be(false)
      end
    end
  end

  describe "#enable_tipping" do
    it "sets tipping_enabled to true for new users" do
      user = User.new
      expect(user.tipping_enabled).to be(false)

      user = build(:user)
      user.save!
      expect(user.tipping_enabled).to be(true)
    end
  end

  describe "#enable_discover_boost" do
    it "sets discover_boost_enabled to true for new users" do
      user = User.new
      expect(user.discover_boost_enabled).to be(false)

      user = build(:user)
      user.save!
      expect(user.discover_boost_enabled).to be(true)
    end
  end

  describe "#enable_product_page_storefront" do
    it "sets product_page_storefront_enabled to true for new users" do
      user = User.new
      expect(user.product_page_storefront_enabled).to be(false)

      user = build(:user)
      user.save!
      expect(user.product_page_storefront_enabled).to be(true)
    end
  end

  describe "#tax_inclusive_pricing_enabled" do
    it "is on for a new account, and keeps the choice of the seller after that" do
      user = create(:user)
      expect(user.reload.tax_inclusive_pricing_enabled?).to be(true)

      user.update!(tax_inclusive_pricing_enabled: false)
      expect(user.reload.tax_inclusive_pricing_enabled?).to be(false)
    end

    it "is off for an account that existed before the setting, until the seller turns it on" do
      user = create(:user)
      user.update_column(:json_data, user.json_data.except("tax_inclusive_pricing_enabled"))
      expect(user.reload.tax_inclusive_pricing_enabled?).to be(false)

      user.update!(name: "Ada")
      expect(user.reload.tax_inclusive_pricing_enabled?).to be(false)

      user.update!(tax_inclusive_pricing_enabled: true)
      expect(user.reload.tax_inclusive_pricing_enabled?).to be(true)
    end
  end

  describe "after_commit callback to enqueue GenerateAvatarVariantJob" do
    let(:user) { create(:user) }

    def attach_avatar
      user.avatar.attach(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
    end

    it "schedules GenerateAvatarVariantJob once a new avatar is committed" do
      attach_avatar

      expect(GenerateAvatarVariantJob.jobs.size).to eq(1)
      expect(GenerateAvatarVariantJob).to have_enqueued_sidekiq_job(user.id)
    end

    it "schedules GenerateAvatarVariantJob only after the avatar file is uploaded" do
      uploaded_when_enqueued = nil
      allow(GenerateAvatarVariantJob).to receive(:perform_async) do
        uploaded_when_enqueued = user.avatar.blob.service.exist?(user.avatar.key)
      end

      attach_avatar

      expect(uploaded_when_enqueued).to be(true)
    end

    it "does not schedule GenerateAvatarVariantJob when something other than the avatar changes" do
      attach_avatar
      GenerateAvatarVariantJob.jobs.clear

      user.update!(name: "Renamed")

      expect(GenerateAvatarVariantJob.jobs.size).to eq(0)
    end

    it "does not schedule GenerateAvatarVariantJob when the avatar is removed" do
      attach_avatar
      GenerateAvatarVariantJob.jobs.clear

      user.avatar = nil
      user.save!

      expect(GenerateAvatarVariantJob.jobs.size).to eq(0)
    end

    it "does not fail the save when Redis is unreachable" do
      allow(GenerateAvatarVariantJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      expect { attach_avatar }.not_to raise_error
    end
  end

  describe "after_commit callback to enqueue GenerateSubscribePreviewJob" do
    before do
      allow_any_instance_of(User).to receive(:generate_subscribe_preview).and_call_original
      @user = create(:user, username: "usernamesample")
      @user.build_seller_profile
      @user.subscribe_preview.attach(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "subscribe_preview.png")),
        filename: "subscribe_preview.png",
        content_type: "image/png"
      )
      @user.seller_profile.save!
      @user.save!
      GenerateSubscribePreviewJob.jobs.clear
    end

    it "does not fail the save when Redis is unreachable" do
      allow(GenerateSubscribePreviewJob).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)
      @user.update!(name: "Renamed")
      @user.subscribe_preview.attach(io: File.open(Rails.root.join("spec", "support", "fixtures", "subscribe_preview.png")), filename: "b.png", content_type: "image/png")
      expect { @user.save! }.not_to raise_error
    end

    it "does not schedule GenerateSubscribePreviewJob when email changes" do
      @user.update!(email: "new.email@example.com")
      expect(GenerateSubscribePreviewJob.jobs.size).to eq(0)
    end

    it "schedules GenerateSubscribePreviewJob when a new user is created" do
      created_user = create(:user, username: "freshuser")
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(created_user.id)
    end

    it "schedules GenerateSubscribePreviewJob when a suspension is cleared" do
      @user.update_column(:user_risk_state, "suspended_for_fraud")
      @user.reload.mark_compliant!(author_name: "iffy", clear_suspension: true)
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when a deleted account is reactivated" do
      @user.update_column(:deleted_at, Time.current)
      @user.reload.reactivate!
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when the username changes" do
      @user.update!(username: "newusername")
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when the name changes" do
      @user.update!(name: "Marty McFly")
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when the bio changes" do
      @user.update!(bio: "I write about woodworking.")
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when the seller highlight_color changes" do
      @user.seller_profile.update!(highlight_color: "#133337")
      @user.save!
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when the seller background_color changes" do
      @user.seller_profile.update!(background_color: "#133337")
      @user.save!
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when the seller font changes" do
      @user.seller_profile.update!(font: "Inter")
      @user.save!
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end

    it "schedules GenerateSubscribePreviewJob when avatar changes" do
      # Avatar updates regenerate the preview.
      @user.avatar.attach(
        io: fixture_file_upload("smilie.png"),
        filename: "smilie.png",
      )
      expect(GenerateSubscribePreviewJob.jobs.size).to eq(1)
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)

      GenerateSubscribePreviewJob.jobs.clear

      # Updates to other attached fields do not regenerate the preview.
      @user.subscribe_preview.attach(
        io: fixture_file_upload("smilie.png"),
        filename: "new_subscribe_preview.png",
      )
      expect(GenerateSubscribePreviewJob.jobs.size).to eq(0)

      # Avatar removal regenerates the preview.
      # Should ideally use `#purge` but the test environment AWS S3 credentials
      # do not have access to remove items.
      @user.avatar = nil
      @user.save!
      expect(GenerateSubscribePreviewJob.jobs.size).to eq(1)
      expect(GenerateSubscribePreviewJob).to have_enqueued_sidekiq_job(@user.id)
    end
  end

  describe "after_save callback to enqueue StripeApplePayDomain jobs" do
    before :each do
      @user = create(:user, username: "usernamesample")
    end

    it "schedules StripeApplePayDomain jobs when username is changed" do
      CreateStripeApplePayDomainWorker.jobs.clear
      @user.username = "newusername"
      @user.save!
      expect(CreateStripeApplePayDomainWorker).to have_enqueued_sidekiq_job(@user.id)
      expect(DeleteStripeApplePayDomainWorker).to have_enqueued_sidekiq_job(@user.id, Subdomain.from_username("usernamesample"))
    end

    it "schedules StripeApplePayDomain jobs when new user is created" do
      expect(CreateStripeApplePayDomainWorker).to have_enqueued_sidekiq_job(@user.id)
      expect(DeleteStripeApplePayDomainWorker.jobs.size).to eq(0)
    end

    it "does not schedule StripeApplePayDomain jobs when username is unchanged" do
      CreateStripeApplePayDomainWorker.jobs.clear
      @user.name = "newname"
      @user.save!
      expect(CreateStripeApplePayDomainWorker.jobs.size).to eq(0)
      expect(DeleteStripeApplePayDomainWorker.jobs.size).to eq(0)
    end
  end

  describe "after_save callback to enqueue SyncStripeBusinessProfileUrlJob" do
    let(:user) { create(:user, username: "oldusername") }

    before { user }

    it "enqueues the sync only after the rename commits" do
      User.transaction do
        user.update!(username: "newusername")

        expect(SyncStripeBusinessProfileUrlJob.jobs.size).to eq(0)
      end

      expect(SyncStripeBusinessProfileUrlJob.jobs.size).to eq(1)
      expect(SyncStripeBusinessProfileUrlJob).to have_enqueued_sidekiq_job(user.id)
    end

    it "does not enqueue the sync when the rename rolls back" do
      User.transaction do
        user.update!(username: "newusername")
        raise ActiveRecord::Rollback
      end

      expect(SyncStripeBusinessProfileUrlJob.jobs.size).to eq(0)
    end

    it "does not enqueue the sync when the username is unchanged" do
      user.update!(name: "New name")

      expect(SyncStripeBusinessProfileUrlJob.jobs.size).to eq(0)
    end

    it "does not enqueue the sync when the first username is set" do
      seller = create(:user, username: nil)

      seller.update!(username: "firstusername")

      expect(SyncStripeBusinessProfileUrlJob.jobs.size).to eq(0)
    end
  end

  describe "after_create #create_global_affiliate!" do
    it "creates a global affiliate record after user creation" do
      user = build(:user)
      expect do
        user.save
      end.to change { GlobalAffiliate.where(affiliate_user_id: user.id).count }.by(1)
    end
  end

  describe "after_create #create_refund_policy!" do
    it "creates a refund policy after user creation" do
      user = build(:user)
      expect { user.save }.to change(SellerRefundPolicy, :count).by(1)
    end
  end

  describe "#generate_username" do
    it "enqueues a job to generate a unique username" do
      user = create(:user, email: "johnsmith@gumroad.com", username: nil)
      expect(GenerateUsernameJob).to have_enqueued_sidekiq_job(user.id)
    end
  end

  describe "#auto_transcode_videos?" do
    before do
      @user = create(:user)
    end

    context "when the seller has $100K revenue" do
      before do
        @user.update!(tier_state: 100_000)
      end

      it "returns true" do
        expect(@user.auto_transcode_videos?).to eq true
      end
    end

    context "when the seller less than $100K revenue" do
      before do
        @user.update!(tier_state: 1_000)
      end

      it "returns false" do
        expect(@user.auto_transcode_videos?).to eq false
      end
    end
  end

  describe "#compliance_info_resettable?" do
    it "returns true if the user doesn't have an active Stripe account" do
      user = create(:user_with_compliance_info)
      expect(user.compliance_info_resettable?).to eq true
    end

    it "returns true if the user doesn't have any purchases or balances associated with an active Stripe account" do
      user = create(:user_with_compliance_info)
      create(:merchant_account, user:)
      expect(user.compliance_info_resettable?).to eq true
    end

    it "returns false if the user has a balance associated with an active Stripe account" do
      user = create(:user_with_compliance_info)
      merchant_account = create(:merchant_account, user:)
      create(:balance, user:, merchant_account:)
      expect(user.compliance_info_resettable?).to eq false
    end

    it "returns false if the user has a purchase associated with an active Stripe account" do
      user = create(:user_with_compliance_info)
      product = create(:product, user:)
      merchant_account = create(:merchant_account, user:)
      create(:purchase, seller: user, merchant_account:, link: product)
      expect(user.compliance_info_resettable?).to eq false
    end
  end

  describe "#form_email" do
    def form_email_from_sql(user) = User.where(id: user.id).pick(Arel.sql(User::FORM_EMAIL_SQL))

    it "ignores a pending address once the account has a confirmed one" do
      user = create(:user, email: "confirmed@example.com", unconfirmed_email: "pending@example.com")

      expect(user.form_email).to eq("confirmed@example.com")
      expect(form_email_from_sql(user)).to eq("confirmed@example.com")
    end

    it "uses the pending address when the account never confirmed one" do
      user = create(:user, email: "first@example.com", confirmed_at: nil)
      user.update_columns(unconfirmed_email: "pending@example.com")

      expect(user.form_email).to eq("pending@example.com")
      expect(form_email_from_sql(user)).to eq("pending@example.com")
    end

    it "uses the pending address when it is the only one" do
      user = create(:user)
      user.update_columns(email: nil, unconfirmed_email: "pending@example.com")

      expect(user.form_email).to eq("pending@example.com")
      expect(form_email_from_sql(user)).to eq("pending@example.com")
    end

    it "is nil when the account has no address" do
      user = create(:user)
      user.update_columns(email: nil, unconfirmed_email: "")

      expect(user.form_email).to be_nil
      expect(form_email_from_sql(user)).to be_nil
    end

    it "moves to the new address when it is confirmed" do
      user = create(:user, email: "old@example.com")
      user.update!(email: "new@example.com")
      expect(user.form_email).to eq("old@example.com")

      user.confirm

      expect(user.form_email).to eq("new@example.com")
    end
  end

  describe "#has_unconfirmed_email?" do
    it "returns true if the user has an unconfirmed email" do
      user = create(:user, unconfirmed_email: Faker::Internet.email)
      expect(user.has_unconfirmed_email?).to eq true
    end

    it "returns true if the user.confirmed? is false" do
      user = create(:user, confirmed_at: nil)
      expect(user.has_unconfirmed_email?).to eq true
    end

    it "return false if the user has a confirmed email" do
      user = create(:user)
      expect(user.has_unconfirmed_email?).to eq false
    end
  end

  describe "#collaborator_for?" do
    let(:user) { create(:user) }
    let(:product) { create(:product) }

    it "returns true if the user is currently a collaborator on another seller's products, false otherwise" do
      create(:collaborator, affiliate_user: user, products: [product])
      expect(user.collaborator_for?(product)).to eq true
      expect(user.collaborator_for?(create(:product))).to eq false
    end

    it "returns false if the user is no longer a collaborator" do
      create(:collaborator, affiliate_user: user, products: [product], deleted_at: 1.day.ago)
      expect(user.collaborator_for?(product)).to eq false
    end

    it "returns false if the user is not a collaborator" do
      create(:collaborator, affiliate_user: user)
      expect(user.collaborator_for?(product)).to eq false
    end
  end

  describe "#alive_cart" do
    let(:user) { create(:user) }

    it "returns an alive cart" do
      cart = create(:cart, user:)
      expect(user.alive_cart).to eq cart
    end

    it "does not return a deleted cart" do
      create(:cart, user:, deleted_at: Time.current)
      expect(user.alive_cart).to be_nil
    end
  end

  describe "#update_audience_members_affiliates" do
    it "changing email updates members records" do
      user = create(:user, email: "original@example.com")

      # add member who is both a follower and an affiliate
      seller_1 = create(:user)
      affiliate_1 = create(:direct_affiliate, seller: seller_1, affiliate_user: user)
      affiliate_1.products << create(:product, user: seller_1)
      create(:active_follower, user: seller_1, email: user.email)
      expect(seller_1.audience_members.find_by(email: user.email, follower: true, affiliate: true)).to be_present

      # add member who is just an affiliate
      seller_2 = create(:user)
      affiliate_2 = create(:direct_affiliate, seller: seller_2, affiliate_user: user)
      affiliate_2.products << create(:product, user: seller_2)
      expect(seller_2.audience_members.find_by(email: user.email, affiliate: true)).to be_present

      # add member who is just an affiliate, to test what happens when their audience wasn't refreshed yet
      seller_3 = create(:user)
      affiliate_3 = create(:direct_affiliate, seller: seller_3, affiliate_user: user)
      affiliate_3.products << create(:product, user: seller_3)
      seller_3.audience_members.find_by(email: user.email, affiliate: true).delete

      user.update!(email: "new@example.com")
      user.confirm

      member_1 = seller_1.audience_members.find_by(email: "original@example.com")
      expect(member_1.follower).to eq(true) # no change
      expect(member_1.affiliate).to eq(false) # removes affiliate from this record

      member_2 = seller_1.audience_members.find_by(email: "new@example.com")
      expect(member_2.affiliate).to eq(true) # moves affiliate to its own member record

      expect(seller_2.audience_members.find_by(email: "original@example.com")).to be_blank # record was removed because it wasn't an affiliate or anything else anymore
      expect(seller_2.audience_members.find_by(email: "new@example.com")).to be_present

      expect(seller_3.audience_members.find_by(email: "original@example.com")).to be_blank # the missing member was ignored
      expect(seller_3.audience_members.find_by(email: "new@example.com")).to be_blank # no change
    end
  end

  describe "#purchasing_power_parity_excluded_product_external_ids" do
    before do
      @user = create(:user)
      @product = create(:product, user: @user)
      create(:product, user: @user)
    end

    it "returns the excluded product external_ids" do
      expect(@user.purchasing_power_parity_excluded_product_external_ids).to eq([])

      @product.update!(purchasing_power_parity_disabled: true)

      expect(@user.purchasing_power_parity_excluded_product_external_ids).to eq([@product.external_id])
    end
  end

  describe "#update_purchasing_power_parity_excluded_products!" do
    before do
      @user = create(:user)
      @product_1 = create(:product, user: @user)
      @product_2 = create(:product, user: @user, purchasing_power_parity_disabled: true)
    end

    it "sets purchasing_power_parity_disabled to true for the passed products and false for excluded products" do
      @user.update_purchasing_power_parity_excluded_products!([@product_1.external_id])

      expect(@user.reload.purchasing_power_parity_excluded_product_external_ids).to eq([@product_1.external_id])
      expect(@product_2.reload.purchasing_power_parity_disabled).to eq(false)
    end

    it "updates PPP flag on a published bundle with no bundle products" do
      bundle = create(:product, user: @user, is_bundle: true, purchase_disabled_at: nil)

      expect do
        @user.update_purchasing_power_parity_excluded_products!([bundle.external_id])
      end.not_to raise_error

      expect(bundle.reload.purchasing_power_parity_disabled).to eq(true)
    end
  end

  describe "#eligible_for_service_products?" do
    let(:user) { create(:user) }

    context "user is at least 30 days old" do
      before do
        user.update!(created_at: 31.days.ago)
      end

      it "returns true" do
        expect(user.eligible_for_service_products?).to eq(true)
      end
    end

    context "user is less than 30 days old" do
      it "returns false" do
        expect(user.eligible_for_service_products?).to eq(false)
      end
    end
  end

  describe "#eligible_for_instant_payouts?" do
    let(:user) { create(:compliant_user) }
    let!(:compliance_info) { create(:user_compliance_info, user:) }
    let!(:payment) { create(:payment_completed, user:) }
    let!(:merchant_account) do
      create(:merchant_account, user:, created_at: 90.days.ago)
    end

    before do
      allow(user).to receive(:payouts_paused?).and_return(false)
    end

    it "returns true when all conditions are met" do
      expect(user.eligible_for_instant_payouts?).to eq(true)
    end

    it "returns false when user is not compliant" do
      [:not_reviewed,
       :on_probation,
       :flagged_for_fraud,
       :flagged_for_tos_violation,
       :suspended_for_fraud,
       :suspended_for_tos_violation].each do |non_compliant_risk_state|
        user.update!(user_risk_state: non_compliant_risk_state)
        expect(user.reload.eligible_for_instant_payouts?).to eq(false)
      end
    end

    it "returns false when payouts are paused" do
      allow(user).to receive(:payouts_paused?).and_return(true)
      expect(user.eligible_for_instant_payouts?).to eq(false)
    end

    it "returns false when the seller has never had a completed payout" do
      user.payments.destroy_all
      expect(user.eligible_for_instant_payouts?).to eq(false)
    end

    it "returns true on the seller's very first completed payout" do
      expect(user.payments.completed.count).to eq(1)
      expect(user.eligible_for_instant_payouts?).to eq(true)
    end

    it "returns false when the Stripe account is younger than 60 days" do
      merchant_account.update!(created_at: 59.days.ago)
      expect(user.reload.eligible_for_instant_payouts?).to eq(false)
    end

    it "returns true once the Stripe account is 60 days old" do
      merchant_account.update!(created_at: 60.days.ago)
      expect(user.reload.eligible_for_instant_payouts?).to eq(true)
    end

    it "returns false when there is no Stripe account to season against" do
      merchant_account.mark_deleted!
      expect(user.reload.eligible_for_instant_payouts?).to eq(false)
    end

    # A payout-method switch, country change or admin recreation makes a fresh
    # MerchantAccount row. Seasoning is inherited from the account it replaced, so a
    # long-standing seller does not re-season from zero.
    it "stays eligible when a seller's account was recreated but an older retired one exists" do
      create_list(:payment_completed, 4, user:)
      merchant_account.delete_charge_processor_account!
      create(:merchant_account, user:, created_at: 10.days.ago)

      expect(user.reload.eligible_for_instant_payouts?).to eq(true)
    end

    it "returns false when the only older account is a rejected setup that never went live" do
      create_list(:payment_completed, 4, user:)
      merchant_account.update!(created_at: 10.days.ago)
      # cleanup_failed_merchant_account's shape: mark_deleted! only, both charge-processor
      # timestamps still NULL, so the row never carried a charge.
      create(:merchant_account, user:, created_at: 90.days.ago, charge_processor_alive_at: nil).mark_deleted!

      expect(user.reload.eligible_for_instant_payouts?).to eq(false)
    end

    it "returns false when the only account ever held is younger than 60 days" do
      create_list(:payment_completed, 4, user:)
      merchant_account.update!(created_at: 10.days.ago)

      expect(user.reload.eligible_for_instant_payouts?).to eq(false)
    end

    context "when the seller only has a connected Stripe account" do
      before do
        # A migrated seller: Connect routing is what makes their connected account the payout
        # destination, and #stripe_account never returns for them again.
        Feature.activate_user(:merchant_migration, user)
      end
      after { Feature.deactivate_user(:merchant_migration, user) }

      let!(:merchant_account) do
        create(:merchant_account_stripe_connect, user:, created_at: 90.days.ago)
      end

      it "returns true when the connected account is seasoned" do
        expect(user.stripe_account).to be_nil
        expect(StripePayoutProcessor.get_payout_details(user, []).first).to eq(merchant_account)
        expect(user.eligible_for_instant_payouts?).to eq(true)
      end

      it "returns false while the connected account is younger than 60 days" do
        merchant_account.update!(created_at: 59.days.ago)

        expect(user.reload.eligible_for_instant_payouts?).to eq(false)
      end

      it "returns false when Connect routing is disabled" do
        allow(user).to receive(:has_stripe_account_connected?).and_return(false)

        expect(StripePayoutProcessor.get_payout_details(user, []).first).to be_nil
        expect(user.eligible_for_instant_payouts?).to eq(false)
      end

      [:deleted_at, :charge_processor_deleted_at].each do |retirement_attribute|
        it "returns false when a Stripe-held balance routes to an account with #{retirement_attribute}" do
          retired_account = create(:merchant_account, user:, created_at: 90.days.ago, retirement_attribute => Time.current)
          balance = create(:balance, user:, merchant_account: retired_account)

          expect(user.stripe_account).to be_nil
          expect(retired_account.holder_of_funds).to eq(HolderOfFunds::STRIPE)
          expect(StripePayoutProcessor.is_balance_payable(balance)).to eq(true)
          expect(StripePayoutProcessor.get_payout_details(user, [balance]).first).to eq(retired_account)
          expect(user.eligible_for_instant_payouts?).to eq(false)
        end
      end

      # Read through the processor's filter: a balance it drops never names a destination, so the
      # claim keeps nothing and the payout is created on the seasoned connected account.
      it "does not gate on a Stripe-held balance the processor cannot pay out" do
        retired_account = create(:merchant_account, user:, created_at: 90.days.ago, deleted_at: Time.current)
        balance = create(:balance, user:, merchant_account: retired_account, holding_currency: Currency::EUR)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([])

        expect(StripePayoutProcessor.is_balance_payable(balance)).to eq(false)
        expect(user.eligible_for_instant_payouts?).to eq(true)
      end

      it "does not block on a retired account whose balance was already paid" do
        retired_account = create(:merchant_account, user:, created_at: 90.days.ago, deleted_at: Time.current)
        create(:balance, user:, merchant_account: retired_account, state: "paid")

        expect(user.eligible_for_instant_payouts?).to eq(true)
      end
    end

    it "returns false for a seller paid through PayPal, with no Stripe account to season" do
      merchant_account.mark_deleted!
      create(:merchant_account_paypal, user:, created_at: 90.days.ago)

      expect(user.reload.eligible_for_instant_payouts?).to eq(false)
    end

    # Only the accounts StripePayoutProcessor.destination_merchant_account can return for this
    # seller have to season: a connected account Connect routing cannot select is not a destination,
    # so gating on it rejected a seller whose payout is created on the managed account.
    context "when the seller also holds a connected Stripe account" do
      let!(:connected_account) { create(:merchant_account_stripe_connect, user:, created_at: 1.day.ago) }

      after { Feature.deactivate_user(:merchant_migration, user) }

      it "does not gate on the connected account while Connect routing cannot select it" do
        expect(user.has_stripe_account_connected?).to eq(false)
        expect(StripePayoutProcessor.destination_merchant_account(user, [])).to eq(merchant_account)

        expect(user.reload.eligible_for_instant_payouts?).to eq(true)
      end

      it "gates on the connected account once Connect routing selects it" do
        Feature.activate_user(:merchant_migration, user)

        expect(user.has_stripe_account_connected?).to eq(true)
        expect(StripePayoutProcessor.destination_merchant_account(user, [])).to eq(connected_account)

        expect(user.reload.eligible_for_instant_payouts?).to eq(false)
      end

      it "returns true once the connected account Connect routing selects is seasoned" do
        Feature.activate_user(:merchant_migration, user)
        connected_account.update!(created_at: 90.days.ago)

        expect(user.reload.eligible_for_instant_payouts?).to eq(true)
      end

      it "returns true when a fresh connected account replaced an older retired connected one" do
        connected_account.update!(created_at: 90.days.ago)
        connected_account.delete_charge_processor_account!
        create(:merchant_account_stripe_connect, user:, created_at: 1.day.ago)
        Feature.activate_user(:merchant_migration, user)

        expect(user.reload.eligible_for_instant_payouts?).to eq(true)
      end
    end

    # Stripe rejected the earlier account outright, so its age is not history we want to
    # lend to the replacement.
    it "returns false when the only older account of that kind was rejected by Stripe" do
      merchant_account.update!(stripe_disabled_reason: "rejected.fraud")
      merchant_account.delete_charge_processor_account!
      create(:merchant_account, user:, created_at: 10.days.ago)

      expect(user.reload.eligible_for_instant_payouts?).to eq(false)
    end

    it "returns false when user is not from the US" do
      user.alive_user_compliance_info.mark_deleted!
      create(:user_compliance_info_canada, user:)
      expect(user.eligible_for_instant_payouts?).to eq(false)
    end
  end

  describe "#instant_payouts_supported?" do
    let(:user) { create(:user) }
    let(:bank_account) { create(:ach_account, user:) }

    before do
      allow(user).to receive(:active_bank_account).and_return(bank_account)
      allow(bank_account).to receive(:supports_instant_payouts?).and_return(true)
      allow(user).to receive(:eligible_for_instant_payouts?).and_return(true)
    end

    it "returns false when user has no active bank account" do
      allow(user).to receive(:active_bank_account).and_return(nil)
      expect(user.instant_payouts_supported?).to eq(false)
    end

    it "returns false when bank account does not support instant payouts" do
      allow(bank_account).to receive(:supports_instant_payouts?).and_return(false)
      expect(user.instant_payouts_supported?).to eq(false)
    end

    it "returns false when user is not eligible for instant payouts" do
      allow(user).to receive(:eligible_for_instant_payouts?).and_return(false)
      expect(user.instant_payouts_supported?).to eq(false)
    end

    it "returns true if user is eligible for instant payouts and their bank account supports them" do
      expect(user.instant_payouts_supported?).to eq(true)
    end
  end

  describe "#payouts_paused?" do
    let(:user) { create(:user) }

    it "returns true when payouts are paused internally" do
      user.payouts_paused_internally = true
      user.payouts_paused_by_user = false
      expect(user.payouts_paused?).to eq(true)
    end

    it "returns true when payouts are paused by user" do
      user.payouts_paused_internally = false
      user.payouts_paused_by_user = true
      expect(user.payouts_paused?).to eq(true)
    end

    it "returns true when payouts are paused both internally and by user" do
      user.payouts_paused_internally = true
      user.payouts_paused_by_user = true
      expect(user.payouts_paused?).to eq(true)
    end

    it "returns false when payouts are not paused" do
      user.payouts_paused_internally = false
      user.payouts_paused_by_user = false
      expect(user.payouts_paused?).to eq(false)
    end
  end

  describe "#payouts_paused_by_source" do
    let!(:seller) { create(:user) }

    it "returns source as admin if payouts are paused internally by an admin" do
      seller.update!(payouts_paused_internally: true)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)

      seller.update!(payouts_paused_internally: true, payouts_paused_by: 1)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)
    end

    it "returns source as stripe if payouts are paused internally by stripe" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_STRIPE)
    end

    it "returns source as system if payouts are automatically paused internally" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
    end

    it "returns source as user if payouts are paused by seller" do
      seller.update!(payouts_paused_internally: false, payouts_paused_by_user: true, payouts_paused_by: nil)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_USER)
    end

    it "returns source as admin if payouts are paused by seller as well as admin" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by_user: true, payouts_paused_by: User.last.id)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)
    end

    it "returns source as stripe if payouts are paused by seller as well as stripe" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by_user: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_STRIPE)
    end

    it "returns source as system if payouts are paused by seller as well as system" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by_user: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
    end
  end

  describe "#payouts_paused_for_reason" do
    let!(:seller) { create(:user) }

    it "returns nil if payouts are not paused internally" do
      expect(seller.payouts_paused_for_reason).to be nil
    end

    it "returns nil if payouts are paused by admin but there are no corresponding comments" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by: User.last.id)
      expect(seller.reload.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)
      expect(seller.payouts_paused_for_reason).to be nil
    end

    it "returns the content of the last comment of payouts_paused type if payouts are paused by admin" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by: User.last.id)
      seller.comments.create!(
        author_id: User.last.id,
        content: "Chargeback rate too high.",
        comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
      )
      expect(seller.reload.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)
      expect(seller.payouts_paused_for_reason).to eq("Chargeback rate too high.")
    end

    it "returns the content of the last payouts_paused comment when payouts are paused by stripe" do
      seller.comments.create!(
        author_name: "Stripe payouts sync",
        content: "Payouts automatically paused by Stripe (disabled reason: requirements.past_due).",
        comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
      )

      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
      expect(seller.reload.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_STRIPE)
      expect(seller.payouts_paused_for_reason).to eq("Payouts automatically paused by Stripe (disabled reason: requirements.past_due).")
    end

    it "returns the system pause reason from the on_probation comment for a system pause" do
      seller.comments.create!(
        author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate],
        content: "Payouts automatically paused due to chargeback rate (5%) exceeding 3% volume.",
        comment_type: Comment::COMMENT_TYPE_ON_PROBATION
      )

      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.reload.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.payouts_paused_for_reason).to eq("Payouts automatically paused due to chargeback rate (5%) exceeding 3% volume.")
    end

    it "returns nil for a system pause whose only on_probation comment is unrelated to payouts" do
      seller.comments.create!(
        author_name: "some_other_probation_reason",
        content: "On probation for an unrelated reason.",
        comment_type: Comment::COMMENT_TYPE_ON_PROBATION
      )

      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.payouts_paused_for_reason).to be nil
    end

    it "returns nil when the current pause is by the system even if a stale Stripe pause comment remains" do
      seller.comments.create!(
        author_name: "Stripe payouts sync",
        content: "Payouts automatically paused by Stripe (disabled reason: listed).",
        comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
      )

      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.reload.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      expect(seller.payouts_paused_for_reason).to be nil
    end

    it "returns nil once payouts are no longer paused even if a stale pause comment remains" do
      seller.comments.create!(
        author_name: "Stripe payouts sync",
        content: "Payouts automatically paused by Stripe (disabled reason: requirements.past_due).",
        comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
      )

      expect(seller.payouts_paused?).to be false
      expect(seller.payouts_paused_for_reason).to be nil
    end
  end

  describe "#minimum_payout_amount_cents" do
    let(:user) { create(:user) }

    it "returns the payout threshold" do
      user.payout_threshold_cents = 20_000
      expect(user.minimum_payout_amount_cents).to eq(20_000)
    end

    it "coerces a threshold stored as a string" do
      # json_data stores whatever its writer was handed, and form-encoded settings
      # requests hand it a string, so a stored threshold can be one.
      user.payout_threshold_cents = "20000"
      expect(user.minimum_payout_amount_cents).to eq(20_000)
    end

    describe "when the user is in a cross-border payout country" do
      let(:user) { create(:user) }
      let!(:compliance_info) { create(:user_compliance_info_korea, user:) }

      it "returns the higher of payout threshold and country minimum" do
        expect(user.minimum_payout_amount_cents).to eq(Payouts::MIN_AMOUNT_CENTS)
        user.payout_threshold_cents = 20_000
        expect(user.minimum_payout_amount_cents).to eq(20_000)
      end
    end

    describe "when Stripe has rejected the user's account" do
      it "returns the rejected-account floor so the remaining balance can be released" do
        create(:merchant_account, user:, stripe_disabled_reason: "rejected.listed")
        user.payout_threshold_cents = 20_000

        expect(user.minimum_payout_amount_cents).to eq(Payouts::REJECTED_ACCOUNT_MIN_AMOUNT_CENTS)
      end

      it "keeps the normal minimum while a verification request is open (appealable rejection)" do
        create(:merchant_account, user:, stripe_disabled_reason: "rejected.listed")
        create(:user_compliance_info_request, user:, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID)
        user.payout_threshold_cents = 20_000

        expect(user.minimum_payout_amount_cents).to eq(20_000)
      end

      it "keeps the normal minimum for non-rejected disabled reasons" do
        create(:merchant_account, user:, stripe_disabled_reason: "under_review")

        expect(user.minimum_payout_amount_cents).to eq(Payouts::MIN_AMOUNT_CENTS)
      end
    end
  end

  describe "#made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?" do
    let(:user) { create(:user) }
    let!(:stripe_connect_account) { create(:merchant_account_stripe_connect, user:) }

    context "when the user has made a successful sale with a Stripe Connect account" do
      before do
        create(:purchase, seller: user, link: create(:product, user:), merchant_account: stripe_connect_account)
      end

      context "when the Stripe Connect account is alive" do
        it "returns true" do
          expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(true)
        end
      end

      context "when the Stripe Connect account has been deleted" do
        before do
          stripe_connect_account.mark_deleted!
        end

        it "returns true" do
          expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(true)
        end
      end
    end

    context "when the user has not made a successful sale with a Stripe Connect account" do
      before do
        create(:failed_purchase, seller: user, link: create(:product, user:), merchant_account: stripe_connect_account)
      end

      it "returns false" do
        expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(false)
      end
    end

    context "when the user has no Stripe Connect account" do
      it "returns false" do
        stripe_connect_account.destroy!

        expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(false)
      end
    end

    context "when the user has made a successful sale with a PayPal Connect account" do
      let!(:paypal_connect_account) { create(:merchant_account_paypal, user:) }

      before do
        create(:purchase, seller: user, link: create(:product, user:), merchant_account: paypal_connect_account)
      end

      context "when the PayPal Connect account is alive" do
        it "returns true" do
          expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(true)
        end
      end

      context "when the PayPal Connect account has been deleted" do
        before do
          paypal_connect_account.mark_deleted!
        end

        it "returns true" do
          expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(true)
        end
      end
    end

    context "when the user has not made a successful sale with a PayPal Connect account" do
      let!(:paypal_connect_account) { create(:merchant_account_paypal, user:) }

      before do
        create(:failed_purchase, seller: user, link: create(:product, user:), merchant_account: paypal_connect_account)
      end

      it "returns false" do
        expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(false)
      end
    end

    context "when the user has no PayPal Connect account" do
      let!(:paypal_connect_account) { create(:merchant_account_paypal, user:) }

      it "returns false" do
        paypal_connect_account.destroy!

        expect(user.made_a_successful_sale_with_a_stripe_connect_or_paypal_connect_account?).to eq(false)
      end
    end
  end

  describe "#eligible_for_abandoned_cart_workflows?" do
    let(:user) { create(:user) }

    context "when user has a Stripe Connect account" do
      let!(:stripe_connect_account) { create(:merchant_account_stripe_connect, user:) }

      it "returns false if the Stripe Connect account has been deleted and there were no linked successful sales" do
        stripe_connect_account.mark_deleted!

        expect(user.eligible_for_abandoned_cart_workflows?).to eq(false)
      end

      it "returns true if the Stripe Connect account has been deleted and there was at least one successful sale with that Stripe Connect account" do
        create(:purchase, seller: user, link: create(:product, user:), merchant_account: stripe_connect_account)
        stripe_connect_account.mark_deleted!

        expect(user.eligible_for_abandoned_cart_workflows?).to eq(true)
      end
    end

    context "when user has a PayPal Connect account" do
      let!(:paypal_connect_account) { create(:merchant_account_paypal, user:) }

      it "returns false if the PayPal Connect account has been deleted and there were no linked successful sales" do
        paypal_connect_account.mark_deleted!

        expect(user.eligible_for_abandoned_cart_workflows?).to eq(false)
      end

      it "returns true if the PayPal Connect account has been deleted and there was at least one successful sale with that PayPal Connect account" do
        create(:purchase, seller: user, link: create(:product, user:), merchant_account: paypal_connect_account)
        paypal_connect_account.mark_deleted!

        expect(user.eligible_for_abandoned_cart_workflows?).to eq(true)
      end
    end

    it "returns true when user has completed payments" do
      create(:payment_completed, user:)
      expect(user.eligible_for_abandoned_cart_workflows?).to eq(true)
    end

    it "returns false when user has no Stripe Connect account and no completed payments" do
      expect(user.eligible_for_abandoned_cart_workflows?).to eq(false)
    end
  end

  describe "#eligible_to_send_emails?" do
    let(:user) { create(:user) }

    context "when user is a team member" do
      it "returns true" do
        user.update!(is_team_member: true)
        expect(user.eligible_to_send_emails?).to eq(true)
      end
    end

    context "when user is not a team member" do
      it "returns true when user has a completed payment and has made minimum required sales" do
        create(:payment_completed, user:)
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        expect(user.eligible_to_send_emails?).to eq(true)
      end

      context "when user has a Stripe Connect account" do
        let!(:stripe_connect_account) { create(:merchant_account_stripe_connect, user:) }

        before do
          allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        end

        it "returns false if the Stripe Connect account has been deleted and there were no linked successful sales" do
          stripe_connect_account.mark_deleted!

          expect(user.eligible_to_send_emails?).to eq(false)
        end

        it "returns true if the Stripe Connect account has been deleted and there was at least one successful sale with that Stripe Connect account" do
          create(:purchase, seller: user, link: create(:product, user:), merchant_account: stripe_connect_account)
          stripe_connect_account.mark_deleted!

          expect(user.eligible_to_send_emails?).to eq(true)
        end
      end

      context "when user has a PayPal Connect account" do
        let!(:paypal_connect_account) { create(:merchant_account_paypal, user:) }

        before do
          allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        end

        it "returns false if the PayPal Connect account has been deleted and there were no linked successful sales" do
          paypal_connect_account.mark_deleted!

          expect(user.eligible_to_send_emails?).to eq(false)
        end

        it "returns true if the PayPal Connect account has been deleted and there was at least one successful sale with that PayPal Connect account" do
          create(:purchase, seller: user, link: create(:product, user:), merchant_account: paypal_connect_account)
          paypal_connect_account.mark_deleted!

          expect(user.eligible_to_send_emails?).to eq(true)
        end
      end

      it "returns false when user is suspended" do
        admin_user = create(:admin_user)
        user.flag_for_fraud(author_id: admin_user.id)
        user.suspend_for_fraud(author_id: admin_user.id)
        expect(user.eligible_to_send_emails?).to eq(false)
      end

      it "returns false for a raw email_sending_override with no parent account" do
        user.update!(email_sending_override: true)
        expect(user.eligible_to_send_emails?).to eq(false)
      end

      context "with a granted email sending override" do
        let(:admin_user) { create(:admin_user) }
        let(:parent) { create(:user, verified: true) }
        let!(:membership) { create(:team_membership, user: parent, seller: user, role: TeamMembership::ROLE_ADMIN) }

        before do
          create(:payment_completed, user: parent)
          user.grant_email_sending_override!(parent:, author: admin_user)
        end

        it "returns true without sales or a completed payment" do
          expect(user.sales_cents_total).to eq(0)
          expect(user.eligible_to_send_emails?).to eq(true)
        end

        it "returns false when the user is suspended" do
          user.flag_for_fraud(author_id: admin_user.id)
          user.suspend_for_fraud(author_id: admin_user.id)
          expect(user.eligible_to_send_emails?).to eq(false)
          expect(user.email_sending_override_active?).to eq(false)
        end

        it "returns false when the user is flagged for fraud" do
          user.flag_for_fraud(author_id: admin_user.id)
          expect(user.eligible_to_send_emails?).to eq(false)
          expect(user.email_sending_override_active?).to eq(false)
        end

        it "returns false when the user is flagged for a terms-of-service violation" do
          user.flag_for_tos_violation(author_id: admin_user.id, product_id: create(:product, user:).id)
          expect(user.reload).to be_flagged_for_tos_violation
          expect(user.eligible_to_send_emails?).to eq(false)
          expect(user.email_sending_override_active?).to eq(false)
        end

        it "returns false once the parent's admin membership is removed" do
          membership.update_as_deleted!
          expect(user.eligible_to_send_emails?).to eq(false)
        end

        it "returns false once the parent is no longer verified" do
          parent.update!(verified: false)
          expect(user.eligible_to_send_emails?).to eq(false)
        end

        it "returns false once the parent is flagged" do
          # The state machine refuses to flag a verified user, so flag first and re-verify.
          parent.update!(verified: false)
          parent.flag_for_fraud(author_id: admin_user.id)
          parent.update!(verified: true)
          expect(parent.reload).to be_flagged_for_fraud
          expect(user.eligible_to_send_emails?).to eq(false)
        end

        it "returns false once the parent is suspended" do
          parent.update!(verified: false)
          parent.flag_for_fraud(author_id: admin_user.id)
          parent.suspend_for_fraud(author_id: admin_user.id)
          parent.update!(verified: true)
          expect(parent.reload).to be_suspended
          expect(user.eligible_to_send_emails?).to eq(false)
        end

        it "returns false once the parent account is deleted" do
          parent.mark_deleted!
          expect(user.eligible_to_send_emails?).to eq(false)
        end

        %i[merchant_account_stripe_connect merchant_account_paypal].each do |merchant_account_factory|
          it "returns false once the parent has no completed payout, despite a successful sale through #{merchant_account_factory}" do
            merchant_account = create(merchant_account_factory, user: parent)
            create(:purchase, seller: parent, link: create(:product, user: parent), merchant_account:)
            parent.payments.update_all(state: "failed")

            expect(parent.send(:has_completed_payouts?)).to eq(true)
            expect(parent.payments.completed.exists?).to eq(false)
            expect(user.email_sending_override_active?).to eq(false)
            expect(user.eligible_to_send_emails?).to eq(false)
          end
        end

        it "returns false when the override is switched off with a string or integer" do
          ["false", "0", 0].each do |value|
            user.update!(email_sending_override: value)
            expect(user.reload.eligible_to_send_emails?).to eq(false)
            user.update!(email_sending_override: true)
          end
        end

        it "returns false after the override is revoked" do
          user.revoke_email_sending_override!(author: admin_user)
          expect(user.reload.eligible_to_send_emails?).to eq(false)
        end
      end

      it "returns false when user has no completed payment" do
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        expect(user.eligible_to_send_emails?).to eq(false)
      end

      it "returns true when user is verified even without a completed payment" do
        user.update!(verified: true)
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        expect(user.eligible_to_send_emails?).to eq(true)
      end

      it "returns false when user is verified but has not made minimum required sales" do
        user.update!(verified: true)
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE - 1)
        expect(user.eligible_to_send_emails?).to eq(false)
      end

      it "returns false when a flagged user is then verified and has no completed payment" do
        # Flag first, then verify: the state machine blocks flagging an
        # already-verified user, but nothing stops verifying a flagged one.
        admin_user = create(:admin_user)
        user.flag_for_fraud(author_id: admin_user.id)
        user.update!(verified: true)
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        expect(user.eligible_to_send_emails?).to eq(false)
      end

      it "returns true when user is flagged but has a completed payment and minimum sales" do
        admin_user = create(:admin_user)
        user.flag_for_fraud(author_id: admin_user.id)
        create(:payment_completed, user:)
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
        expect(user.eligible_to_send_emails?).to eq(true)
      end

      it "returns false when user has not made minimum required sales" do
        create(:payment_completed, user:)
        allow(user).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE - 1)
        expect(user.eligible_to_send_emails?).to eq(false)
      end
    end
  end

  describe "#grant_email_sending_override!" do
    let(:brand) { create(:user) }
    let(:parent) { create(:user, verified: true) }
    let(:admin_user) { create(:admin_user) }
    let!(:membership) { create(:team_membership, user: parent, seller: brand, role: TeamMembership::ROLE_ADMIN) }

    before { create(:payment_completed, user: parent) }

    def expect_grant_refused(message, author: admin_user, parent: self.parent)
      expect do
        expect { brand.grant_email_sending_override!(parent:, author:) }.to raise_error(ArgumentError, message)
      end.not_to change { brand.comments.count }
      expect(brand.reload.email_sending_override?).to eq(false)
      expect(brand.email_sending_override_parent_id).to be_nil
    end

    it "turns the override on and records the grantor and parent account" do
      expect do
        brand.grant_email_sending_override!(parent:, author: admin_user)
      end.to change { brand.comments.count }.by(1)

      brand.reload
      expect(brand.email_sending_override?).to eq(true)
      expect(brand.email_sending_override_parent_id).to eq(parent.id)
      expect(brand.email_sending_override_active?).to eq(true)
      comment = brand.comments.last
      expect(comment.author_id).to eq(admin_user.id)
      expect(comment.comment_type).to eq(Comment::COMMENT_TYPE_NOTE)
      expect(comment.content).to eq("Email sending override granted by #{admin_user.email} on the strength of parent account #{parent.id}.")
    end

    it "refuses an author who is not a Gumroad team member" do
      expect_grant_refused("author must be a Gumroad team member", author: create(:user))
      expect_grant_refused("author must be a Gumroad team member", author: nil)
    end

    it "refuses a parent that is not a user" do
      expect_grant_refused("parent must be a User", parent: parent.id)
    end

    it "refuses a parent with no admin membership on the account" do
      expect_grant_refused("parent must be an admin of this account", parent: create(:user, verified: true))
    end

    it "refuses a parent whose membership has a non-admin role" do
      membership.update!(role: TeamMembership::ROLE_MARKETING)
      expect_grant_refused("parent must be an admin of this account")
    end

    it "refuses a parent whose admin membership was removed" do
      membership.update_as_deleted!
      expect_grant_refused("parent must be an admin of this account")
    end

    it "refuses a parent that is not verified" do
      parent.update!(verified: false)
      expect_grant_refused(/parent must be verified/)
    end

    it "refuses a deleted parent" do
      parent.mark_deleted!
      expect_grant_refused(/parent must be verified/)
    end

    it "refuses a parent without a completed payout" do
      parent.payments.update_all(state: "failed")
      expect_grant_refused(/parent must be verified, have a completed payout/)
    end

    %i[merchant_account_stripe_connect merchant_account_paypal].each do |merchant_account_factory|
      it "refuses a parent whose only payout signal is a successful sale through #{merchant_account_factory}" do
        parent.payments.update_all(state: "failed")
        merchant_account = create(merchant_account_factory, user: parent)
        create(:purchase, seller: parent, link: create(:product, user: parent), merchant_account:)

        # The ordinary seller check still counts that sale; the override requires a completed payout.
        expect(parent.send(:has_completed_payouts?)).to eq(true)
        expect(parent.payments.completed.exists?).to eq(false)
        expect_grant_refused(/parent must be verified, have a completed payout/)
      end
    end

    it "refuses a flagged parent" do
      parent.update!(verified: false)
      parent.flag_for_fraud(author_id: admin_user.id)
      parent.update!(verified: true)
      expect_grant_refused(/not be flagged or suspended/)
    end

    it "refuses a suspended parent" do
      parent.update!(verified: false)
      parent.flag_for_fraud(author_id: admin_user.id)
      parent.suspend_for_fraud(author_id: admin_user.id)
      parent.update!(verified: true)
      expect_grant_refused(/not be flagged or suspended/)
    end

    it "refuses a flagged or suspended account" do
      brand.flag_for_fraud(author_id: admin_user.id)
      expect_grant_refused("account must not be flagged or suspended")
      brand.suspend_for_fraud(author_id: admin_user.id)
      expect_grant_refused("account must not be flagged or suspended")
    end

    it "leaves the override off when the audit comment cannot be saved" do
      allow_any_instance_of(Comment).to receive(:save!).and_raise(ActiveRecord::RecordInvalid)

      expect { brand.grant_email_sending_override!(parent:, author: admin_user) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(brand.reload.email_sending_override?).to eq(false)
      expect(brand.email_sending_override_parent_id).to be_nil
    end

    it "grants on the current row when called on a stale instance" do
      brand.grant_email_sending_override!(parent:, author: admin_user)
      stale = User.find(brand.id)
      User.find(brand.id).revoke_email_sending_override!(author: admin_user)

      stale.grant_email_sending_override!(parent:, author: admin_user)

      brand.reload
      expect(brand.email_sending_override_parent_id).to eq(parent.id)
      expect(brand.email_sending_override_active?).to eq(true)
      expect(brand.comments.order(:id).last.content).to start_with("Email sending override granted")
    end

    it "checks the account's current risk state rather than a stale instance's" do
      stale = User.find(brand.id)
      User.find(brand.id).flag_for_fraud(author_id: admin_user.id)

      expect do
        expect { stale.grant_email_sending_override!(parent:, author: admin_user) }.to raise_error(ArgumentError, "account must not be flagged or suspended")
      end.not_to change { brand.comments.count }
      expect(brand.reload.email_sending_override?).to eq(false)
    end

    it "refuses an instance with unsaved changes without writing anything" do
      brand.name = "Unsaved name"

      expect do
        expect { brand.grant_email_sending_override!(parent:, author: admin_user) }.to raise_error(RuntimeError, /unpersisted changes/)
      end.not_to change { brand.comments.count }
      expect(User.find(brand.id).email_sending_override?).to eq(false)
    end
  end

  describe "#revoke_email_sending_override!" do
    let(:brand) { create(:user) }
    let(:parent) { create(:user, verified: true) }
    let(:admin_user) { create(:admin_user) }

    before do
      create(:team_membership, user: parent, seller: brand, role: TeamMembership::ROLE_ADMIN)
      create(:payment_completed, user: parent)
      brand.grant_email_sending_override!(parent:, author: admin_user)
    end

    it "turns the override off, clears the parent and records who revoked it" do
      revoker = create(:admin_user)
      expect do
        brand.revoke_email_sending_override!(author: revoker)
      end.to change { brand.comments.count }.by(1)

      brand.reload
      expect(brand.email_sending_override?).to eq(false)
      expect(brand.email_sending_override_parent_id).to be_nil
      expect(brand.email_sending_override_active?).to eq(false)
      comment = brand.comments.last
      expect(comment.author_id).to eq(revoker.id)
      expect(comment.comment_type).to eq(Comment::COMMENT_TYPE_NOTE)
      expect(comment.content).to eq("Email sending override revoked by #{revoker.email} (parent account #{parent.id}).")
    end

    it "refuses an author who is not a Gumroad team member" do
      expect do
        expect { brand.revoke_email_sending_override!(author: create(:user)) }.to raise_error(ArgumentError, "author must be a Gumroad team member")
      end.not_to change { brand.comments.count }
      expect(brand.reload.email_sending_override_active?).to eq(true)
    end

    it "keeps the override when the audit comment cannot be saved" do
      allow_any_instance_of(Comment).to receive(:save!).and_raise(ActiveRecord::RecordInvalid)

      expect { brand.revoke_email_sending_override!(author: admin_user) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(brand.reload.email_sending_override_active?).to eq(true)
    end

    it "revokes the current row when called on a stale instance" do
      brand.revoke_email_sending_override!(author: admin_user)
      stale = User.find(brand.id)
      User.find(brand.id).grant_email_sending_override!(parent:, author: admin_user)

      stale.revoke_email_sending_override!(author: admin_user)

      brand.reload
      expect(brand.email_sending_override?).to eq(false)
      expect(brand.email_sending_override_active?).to eq(false)
      expect(brand.comments.order(:id).last.content).to eq("Email sending override revoked by #{admin_user.email} (parent account #{parent.id}).")
    end
  end

  describe "#email_sending_override" do
    let(:user) { create(:user) }

    it "casts written values to a boolean" do
      { true => true, "true" => true, "1" => true, 1 => true,
        false => false, "false" => false, "0" => false, 0 => false, nil => false, "" => false }.each do |value, expected|
        user.update!(email_sending_override: value)
        expect(user.reload.email_sending_override).to be(expected), "#{value.inspect} was read back as #{user.email_sending_override.inspect}"
        expect(user.email_sending_override?).to be(expected)
        expect(user.json_data["email_sending_override"]).to be(expected)
      end
    end

    it "casts a string already stored in json_data" do
      user.json_data["email_sending_override"] = "false"
      expect(user.email_sending_override?).to be(false)
    end
  end

  describe "#has_all_eligible_refund_policies_as_no_refunds?" do
    let(:seller) { create(:named_seller) }
    let(:product1) { create(:product, user: seller) }
    let(:product2) { create(:product, user: seller) }
    let!(:refund_policy1) { create(:product_refund_policy, seller:, product: product1) }
    let!(:refund_policy2) { create(:product_refund_policy, seller:, product: product2) }

    context "when all refund policies are no-refunds" do
      before do
        allow_any_instance_of(ProductRefundPolicy).to receive(:published_and_no_refunds?).and_return(true)
      end

      it "returns true" do
        expect(seller.has_all_eligible_refund_policies_as_no_refunds?).to be true
      end
    end

    context "when some refund policies are not no-refunds" do
      it "returns false" do
        expect(seller.has_all_eligible_refund_policies_as_no_refunds?).to be false
      end
    end

    context "when user has no refund policies" do
      before do
        refund_policy1.destroy!
        refund_policy2.destroy!
      end

      it "returns false" do
        expect(seller.has_all_eligible_refund_policies_as_no_refunds?).to be false
      end
    end
  end

  describe "#accessible_communities_ids" do
    let!(:user) { create(:user) }
    let!(:product) { create(:product, user:) }
    let!(:other_product) { create(:product) }

    context "when user is a seller" do
      let!(:community) { create(:community, seller: user, resource: product) }

      it "includes communities owned by the seller" do
        product.update!(community_chat_enabled: true)
        expect(user.accessible_communities_ids).to eq([community.id])
      end

      it "excludes communities where the resource is deleted" do
        product.update!(community_chat_enabled: true)
        product.mark_deleted!
        expect(user.accessible_communities_ids).to eq([])
      end

      it "excludes communities when community chat is disabled" do
        product.update!(community_chat_enabled: false)
        expect(user.accessible_communities_ids).to eq([])
      end
    end

    context "when user is a buyer" do
      let!(:other_community) { create(:community, seller: other_product.user, resource: other_product) }
      let!(:purchase) { create(:purchase, purchaser: user, link: other_product) }

      it "includes communities of purchased products" do
        other_product.update!(community_chat_enabled: true)
        expect(user.accessible_communities_ids).to eq([other_community.id])
      end

      it "excludes communities where the resource is deleted" do
        other_product.update!(community_chat_enabled: true)
        other_product.mark_deleted!
        expect(user.accessible_communities_ids).to eq([])
      end

      it "excludes communities when community chat is disabled" do
        other_product.update!(community_chat_enabled: false)
        expect(user.accessible_communities_ids).to eq([])
      end

      context "when purchase is made with email" do
        let!(:purchase) { create(:purchase, purchaser: nil, email: user.email, link: other_product) }

        it "includes communities of purchased products" do
          other_product.update!(community_chat_enabled: true)
          expect(user.accessible_communities_ids).to eq([other_community.id])
        end
      end
    end

    context "when user is both seller and buyer" do
      let!(:community) { create(:community, seller: user, resource: product) }
      let!(:other_community) { create(:community, seller: other_product.user, resource: other_product) }
      let!(:purchase) { create(:purchase, purchaser: user, link: other_product) }

      it "includes both seller and buyer communities" do
        product.update!(community_chat_enabled: true)
        other_product.update!(community_chat_enabled: true)
        expect(user.accessible_communities_ids.uniq).to match_array([community.id, other_community.id])
      end

      it "excludes communities where community chat is disabled" do
        product.update!(community_chat_enabled: false)
        other_product.update!(community_chat_enabled: false)
        expect(user.accessible_communities_ids).to eq([])
      end
    end
  end

  describe "#is_buyer?" do
    let(:user) { create(:user) }

    context "with a purchase" do
      before { create(:purchase, purchaser: user, email: user.email) }

      it "is true when the account's only product is deleted" do
        create(:product, user:).mark_deleted!

        expect(user.is_buyer?).to be(true)
      end

      it "is false with an unpublished product" do
        create(:product, user:, purchase_disabled_at: Time.current)

        expect(user.is_buyer?).to be(false)
      end

      it "is false when a deleted product had a sale" do
        product = create(:product, user:)
        create(:purchase, link: product, seller: user)
        product.mark_deleted!

        expect(user.is_buyer?).to be(false)
      end
    end

    it "is true with only a received gift" do
      create(:purchase, :gift_receiver, purchaser: user, email: user.email)

      expect(user.is_buyer?).to be(true)
    end

    it "is true with only a free trial" do
      create(:free_trial_membership_purchase, purchaser: user, email: user.email)

      expect(user.is_buyer?).to be(true)
    end

    it "is false without a purchase" do
      expect(user.is_buyer?).to be(false)
    end
  end

  describe "#has_accessible_communities?" do
    let!(:user) { create(:user) }
    let(:product) { create(:product, user:, community_chat_enabled: true) }
    let(:other_product) { create(:product, community_chat_enabled: true) }

    def expect_parity_with_accessible_communities_ids(expected)
      expect(user.accessible_communities_ids.any?).to eq(expected)
      expect(user.has_accessible_communities?).to eq(expected)
    end

    it "returns false when the user has no communities" do
      create(:product, user:)
      create(:purchase, purchaser: user, link: create(:product))

      expect_parity_with_accessible_communities_ids(false)
    end

    shared_examples "a reachable community" do
      it "returns true" do
        expect_parity_with_accessible_communities_ids(true)
      end

      it "returns false when the product is deleted" do
        community_product.mark_deleted!
        expect_parity_with_accessible_communities_ids(false)
      end

      it "returns false when the product is banned" do
        community_product.update!(banned_at: Time.current)
        expect_parity_with_accessible_communities_ids(false)
      end

      it "returns false when the product is unpublished" do
        community_product.update!(purchase_disabled_at: Time.current)
        expect_parity_with_accessible_communities_ids(false)
      end

      it "returns false when community chat is disabled" do
        community_product.update!(community_chat_enabled: false)
        expect_parity_with_accessible_communities_ids(false)
      end

      it "returns false when the community is deleted" do
        community.mark_deleted!
        expect_parity_with_accessible_communities_ids(false)
      end
    end

    shared_examples "a purchased community" do
      include_examples "a reachable community"

      it "returns false when the purchase is not successful" do
        purchase.update!(purchase_state: "failed")
        expect_parity_with_accessible_communities_ids(false)
      end
    end

    context "when the user owns a community" do
      let(:community_product) { product }
      let!(:community) { create(:community, seller: user, resource: product) }

      include_examples "a reachable community"

      it "stops after one query" do
        expect(count_queries { user.has_accessible_communities? }).to eq(1)
      end
    end

    context "when the user bought a product with a community" do
      let(:community_product) { other_product }
      let!(:community) { create(:community, seller: other_product.user, resource: other_product) }

      context "with their account" do
        let!(:purchase) { create(:purchase, purchaser: user, link: other_product) }

        include_examples "a purchased community"

        it "stops after the seller and purchaser lookups" do
          expect(count_queries { user.has_accessible_communities? }).to eq(2)
        end
      end

      context "with their email from another account" do
        let!(:purchase) { create(:purchase, purchaser: create(:user), email: user.email, link: other_product) }

        include_examples "a purchased community"
      end

      context "with their email and no account" do
        let!(:purchase) { create(:purchase, purchaser: nil, email: user.email, link: other_product) }

        include_examples "a purchased community"
      end
    end

    context "with a purchase in a given state" do
      let(:community_product) { other_product }
      let!(:community) { create(:community, seller: other_product.user, resource: other_product) }
      let!(:purchase) { create(:purchase, purchaser: user, link: other_product) }

      it "allows a gift receiver leg, by account" do
        purchase.update!(is_gift_receiver_purchase: true)
        purchase.update_columns(purchase_state: "gift_receiver_purchase_successful")
        expect_parity_with_accessible_communities_ids(true)
      end

      it "allows a gift receiver leg, by email only" do
        purchase.update!(is_gift_receiver_purchase: true)
        purchase.update_columns(purchase_state: "gift_receiver_purchase_successful", purchaser_id: nil, email: user.email)
        expect_parity_with_accessible_communities_ids(true)
      end

      it "allows a gift sender leg" do
        purchase.update!(is_gift_sender_purchase: true)
        expect_parity_with_accessible_communities_ids(true)
      end

      %w[not_charged preorder_authorization_successful].each do |state|
        it "allows #{state}" do
          purchase.update_columns(purchase_state: state)
          expect_parity_with_accessible_communities_ids(true)
        end
      end

      it "denies a refunded purchase" do
        purchase.update_columns(stripe_refunded: true)
        expect_parity_with_accessible_communities_ids(false)
      end

      it "denies a charged back purchase" do
        purchase.update_columns(chargeback_date: Time.current)
        expect_parity_with_accessible_communities_ids(false)
      end

      it "denies a purchase whose access was revoked" do
        purchase.update!(is_access_revoked: true)
        expect_parity_with_accessible_communities_ids(false)
      end
    end

    it "does not match guest purchases without an email when the user has a nil email" do
      create(:community, seller: other_product.user, resource: other_product)
      create(:purchase, purchaser: nil, link: other_product).update_column(:email, nil)
      user.update_column(:email, nil)

      expect_parity_with_accessible_communities_ids(false)
    end

    it "runs three LIMIT 1 lookups when nothing matches" do
      create(:community, seller: other_product.user, resource: other_product)

      expect(count_queries { user.has_accessible_communities? }).to eq(3)
      expect(count_queries(matching: /LIMIT 1\z/) { user.has_accessible_communities? }).to eq(3)
    end
  end

  describe "#purchased_small_bets?" do
    let(:user) { create(:user) }
    let(:small_bets_product) { create(:product) }

    before do
      allow(GlobalConfig).to receive(:get)
        .with("SMALL_BETS_PRODUCT_ID", 2866567)
        .and_return(small_bets_product.id)
    end

    it "returns true if the user has purchased the small bets product" do
      expect(user.purchased_small_bets?).to eq(false)

      create(:purchase, purchaser: user, link: small_bets_product)

      expect(user.purchased_small_bets?).to eq(true)
    end
  end

  describe "#eligible_for_ai_product_generation?" do
    let(:user) { create(:user) }

    before do
      user.confirm
      allow(user).to receive(:sales_cents_total).and_return(15_000)
    end

    it "returns true when user has completed payments" do
      create(:payment_completed, user:)
      expect(user.eligible_for_ai_product_generation?).to eq(true)
    end

    it "returns true when user made successful sale with Stripe Connect account" do
      stripe_connect_account = create(:merchant_account_stripe_connect, user:)
      create(:purchase, seller: user, link: create(:product, user:), merchant_account: stripe_connect_account)
      expect(user.eligible_for_ai_product_generation?).to eq(true)
    end

    it "returns true when user made successful sale with PayPal Connect account" do
      paypal_connect_account = create(:merchant_account_paypal, user:)
      create(:purchase, seller: user, link: create(:product, user:), merchant_account: paypal_connect_account)
      expect(user.eligible_for_ai_product_generation?).to eq(true)
    end

    it "returns false when user has no completed payments or successful sales" do
      expect(user.eligible_for_ai_product_generation?).to eq(false)
    end

    it "returns false when user is not confirmed" do
      user.update!(confirmed_at: nil)
      create(:payment_completed, user:)
      expect(user.eligible_for_ai_product_generation?).to eq(false)
    end

    it "returns false when user is suspended" do
      user.update!(user_risk_state: :suspended_for_fraud)
      create(:payment_completed, user:)
      expect(user.eligible_for_ai_product_generation?).to eq(false)
    end

    it "returns false when user has insufficient sales" do
      allow(user).to receive(:sales_cents_total).and_return(5_000)
      create(:payment_completed, user:)
      expect(user.eligible_for_ai_product_generation?).to eq(false)
    end

    it "returns true regardless of other conditions in development environment" do
      allow(Rails.env).to receive(:development?).and_return(true)
      user.update!(confirmed_at: nil)
      user.update!(user_risk_state: :suspended_for_fraud)
      allow(user).to receive(:sales_cents_total).and_return(0)

      expect(user.eligible_for_ai_product_generation?).to eq(true)
    end
  end

  describe "#can_create_physical_products?" do
    let(:user) { create(:user, created_at: 91.days.ago) }

    before do
      user.confirm
      allow(user).to receive(:sales_cents_total).and_return(100_000)
      create(:payment_completed, user:)
    end

    it "returns true for a 90+ day old, paid seller with $1,000+ in sales" do
      expect(user.can_create_physical_products?).to eq(true)
    end

    it "returns false under $1,000 in sales" do
      allow(user).to receive(:sales_cents_total).and_return(99_999)
      expect(user.can_create_physical_products?).to eq(false)
    end

    it "returns false for an account younger than 90 days" do
      user.update!(created_at: 89.days.ago)
      expect(user.can_create_physical_products?).to eq(false)
    end

    it "returns false without a completed payout" do
      user.payments.delete_all
      expect(user.can_create_physical_products?).to eq(false)
    end

    it "returns false when not confirmed" do
      user.update!(confirmed_at: nil)
      expect(user.can_create_physical_products?).to eq(false)
    end

    it "returns false when suspended" do
      user.update!(user_risk_state: :suspended_for_fraud)
      expect(user.can_create_physical_products?).to eq(false)
    end

    it "does not query sales for a new account" do
      user.update!(created_at: 1.day.ago)
      expect(user).not_to receive(:sales_cents_total)
      user.can_create_physical_products?
    end

    context "when the seller was approved under the old manual flag" do
      let(:user) { create(:user, created_at: 1.day.ago) }

      before do
        user.payments.delete_all
        allow(user).to receive(:sales_cents_total).and_return(0)
        user.update!(DEPRECATED_can_create_physical_products: true)
      end

      it "keeps the ability without meeting the bar" do
        expect(user.can_create_physical_products?).to eq(true)
      end

      it "still loses it on suspension" do
        user.update!(user_risk_state: :suspended_for_fraud)
        expect(user.can_create_physical_products?).to eq(false)
      end
    end

    context "when the seller already lists a physical product" do
      let(:user) { create(:user, created_at: 1.day.ago) }

      before do
        user.payments.delete_all
        allow(user).to receive(:sales_cents_total).and_return(0)
        create(:physical_product, user:)
      end

      it "keeps the ability regardless of the bar" do
        expect(user.can_create_physical_products?).to eq(true)
      end

      it "still loses it on suspension" do
        user.update!(user_risk_state: :suspended_for_fraud)
        expect(user.can_create_physical_products?).to eq(false)
      end

      it "ignores deleted physical products" do
        user.links.each { |l| l.update!(deleted_at: Time.current) }
        expect(user.can_create_physical_products?).to eq(false)
      end
    end
  end

  describe "#eligible_for_store_agent?" do
    let(:user) { create(:user) }

    before do
      user.confirm
      allow(user).to receive(:sales_cents_total).and_return(15_000)
    end

    it "returns true when user has $100+ in sales and a completed payout" do
      create(:payment_completed, user:)
      expect(user.eligible_for_store_agent?).to eq(true)
    end

    it "returns true when user made a successful sale with a Stripe Connect account" do
      stripe_connect_account = create(:merchant_account_stripe_connect, user:)
      create(:purchase, seller: user, link: create(:product, user:), merchant_account: stripe_connect_account)
      expect(user.eligible_for_store_agent?).to eq(true)
    end

    it "returns false when user has no completed payouts or successful sales" do
      expect(user.eligible_for_store_agent?).to eq(false)
    end

    it "returns false when user has the payout but under $100 in sales" do
      allow(user).to receive(:sales_cents_total).and_return(9_999)
      create(:payment_completed, user:)
      expect(user.eligible_for_store_agent?).to eq(false)
    end

    it "returns true at exactly $100 in sales with a completed payout" do
      allow(user).to receive(:sales_cents_total).and_return(10_000)
      create(:payment_completed, user:)
      expect(user.eligible_for_store_agent?).to eq(true)
    end

    it "returns false when user is not confirmed" do
      user.update!(confirmed_at: nil)
      create(:payment_completed, user:)
      expect(user.eligible_for_store_agent?).to eq(false)
    end

    it "returns false when user is suspended" do
      user.update!(user_risk_state: :suspended_for_fraud)
      create(:payment_completed, user:)
      expect(user.eligible_for_store_agent?).to eq(false)
    end

    it "returns true regardless of other conditions in development environment" do
      allow(Rails.env).to receive(:development?).and_return(true)
      user.update!(confirmed_at: nil)
      allow(user).to receive(:sales_cents_total).and_return(0)

      expect(user.eligible_for_store_agent?).to eq(true)
    end

    # This predicate runs on every Inertia render via policies_props, and
    # sales_cents_total is an Elasticsearch aggregation that blows up when the
    # index is absent. A seller with no completed payout must never reach it.
    it "does not touch sales_cents_total when the seller has no completed payout" do
      expect(user).to_not receive(:sales_cents_total)
      expect(user.eligible_for_store_agent?).to eq(false)
    end

    it "re-evaluates on every call so a suspension revokes access on the same object" do
      create(:payment_completed, user:)
      expect(user.eligible_for_store_agent?).to eq(true)

      user.update!(user_risk_state: :suspended_for_fraud)

      expect(user.eligible_for_store_agent?).to eq(false)
    end

    it "re-evaluates on every call so a newly eligible seller is not held to an earlier denial" do
      expect(user.eligible_for_store_agent?).to eq(false)

      create(:payment_completed, user:)

      expect(user.eligible_for_store_agent?).to eq(true)
    end
  end

  describe ".id?" do
    context "with valid numeric values" do
      it "returns true for integer 1" do
        expect(User.id?(1)).to be(true)
      end

      it "returns true for string '1'" do
        expect(User.id?("1")).to be(true)
      end

      it "returns true for large numeric string" do
        expect(User.id?("7269625173515")).to be(true)
      end

      it "returns true for large integer" do
        expect(User.id?(7269625173515)).to be(true)
      end
    end

    context "with invalid non-numeric values" do
      it "returns false for string '1gum'" do
        expect(User.id?("1gum")).to be(false)
      end

      it "returns false for string with special characters" do
        expect(User.id?("1test@gumroad.com")).to be(false)
      end
    end

    context "with blank values" do
      it "returns false for nil" do
        expect(User.id?(nil)).to be(false)
      end

      it "returns false for empty string" do
        expect(User.id?("")).to be(false)
      end

      it "returns false for blank string" do
        expect(User.id?("   ")).to be(false)
      end
    end
  end
end
