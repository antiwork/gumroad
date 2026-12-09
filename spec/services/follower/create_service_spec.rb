# frozen_string_literal: false

describe Follower::CreateService do
  let(:user) { create(:user) }
  let(:follower_user) { create(:user) }
  let(:follower) { create(:follower, user:) }
  let(:active_follower) { create(:active_follower, user:) }
  let(:deleted_follower) { create(:deleted_follower, user:) }

  it "still relinks another creator's existing follow to whatever account the form resolves" do
    linked = create(:active_follower, user:, email: "relink@example.com", follower_user_id: follower_user.id)

    described_class.perform(followed_user: user, follower_email: linked.email, follower_attributes: { follower_user_id: nil })
    expect(linked.reload.follower_user_id).to be_nil

    described_class.perform(followed_user: user, follower_email: linked.email, follower_attributes: { follower_user_id: follower_user.id })
    expect(linked.reload.follower_user_id).to eq(follower_user.id)
  end

  it "returns the retired-newsletter error, not an exception, when retirement commits after its first check" do
    deleted_follower
    FeatureAnnouncementNewsletterCutover.create!(seller: user, state: "retired", cutoff_at: 1.day.ago, retired_at: Time.current)
    allow(FeatureAnnouncementNewsletterCutover).to receive(:retired_for?).and_return(false) # read just before the commit

    result = described_class.perform(followed_user: user, follower_email: deleted_follower.email)

    expect(result.errors.full_messages).to eq([Follower::RETIRED_NEWSLETTER_MESSAGE])
    expect(deleted_follower.reload.deleted_at).to be_present
  end

  it "keeps dependent confirmation reads on primary" do
    service = described_class.new(followed_user: user, follower_email: follower.email)
    expect(service).to receive(:confirm_follower) do
      expect(ApplicationRecord.connected_to_stack).to include(
        include(role: :writing, klasses: include(ApplicationRecord))
      )
    end

    service.perform
  end

  it "records the waitlist entry for a visitor who already follows the seller" do
    product = create(:product, user:)

    described_class.perform(followed_user: user, follower_email: active_follower.email, waitlist_product: product)

    expect(active_follower.reload.waitlist_entries.map(&:product_id)).to eq [product.id]
  end

  it "records a repeat signup without logging a write failure" do
    product = create(:product, user:)
    allow(Rails.logger).to receive(:error)

    described_class.perform(followed_user: user, follower_email: active_follower.email, waitlist_product: product)
    described_class.perform(followed_user: user, follower_email: active_follower.email, waitlist_product: product)

    expect(Rails.logger).not_to have_received(:error)
    expect(active_follower.reload.waitlist_entries.map(&:product_id)).to eq [product.id]
  end

  it "sends the product-aware confirmation email" do
    product = create(:product, user:)
    follower = create(:follower, user:, email: "waitlist@example.com")

    expect do
      described_class.perform(followed_user: user, follower_email: follower.email, waitlist_product: product)
    end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, follower.id, product.id)
  end

  it "sends no confirmation email to a confirmed follower joining a waitlist" do
    product = create(:product, user:)

    expect do
      described_class.perform(followed_user: user, follower_email: active_follower.email, waitlist_product: product)
    end.not_to have_enqueued_mail(FollowerMailer, :confirm_follower)

    expect(active_follower.reload.waitlist_entries.map(&:product_id)).to eq [product.id]
    expect(active_follower.reload.confirmed?).to be(true)
  end

  it "records no waitlist entry when no product is given" do
    expect do
      described_class.perform(followed_user: user, follower_email: "plain@example.com")
    end.not_to change { WaitlistEntry.count }
  end

  describe "recording the waitlist entry" do
    let(:product) { create(:product, user:) }

    before { allow(Rails.logger).to receive(:error).and_call_original }

    # Commits the same entry right after the service's lookup misses, outside the savepoint its insert runs in.
    def write_competing_entry_after_lookup
      @competed = false
      allow_any_instance_of(ActiveRecord::Relation).to receive(:find_by).and_wrap_original do |original, *args|
        original.call(*args).tap do |found|
          next if found || @competed || original.receiver.klass != WaitlistEntry

          WaitlistEntry.insert_all([{ follower_id: follower.id, product_id: product.id }])
          @competed = true
        end
      end
    end

    { "the uniqueness validation" => false, "the unique index" => true }.each do |guard, skip_validation|
      it "uses the entry a concurrent signup wrote when #{guard} rejects the insert" do
        write_competing_entry_after_lookup
        allow_any_instance_of(WaitlistEntry).to receive(:valid?).and_return(true) if skip_validation

        expect do
          described_class.perform(followed_user: user, follower_email: follower.email, waitlist_product: product)
        end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, follower.id, product.id)

        expect(@competed).to be(true)
        expect(WaitlistEntry.where(follower:, product:).count).to eq 1
        expect(Rails.logger).not_to have_received(:error).with(/Cannot record waitlist entry/)
      end
    end

    it "logs an entry it cannot write and still asks the visitor to confirm" do
      allow_any_instance_of(WaitlistEntry).to receive(:valid?).and_wrap_original do |original, *args|
        original.call(*args)
        original.receiver.errors.add(:product, :blank)
        false
      end

      expect do
        described_class.perform(followed_user: user, follower_email: follower.email, waitlist_product: product)
      end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, follower.id)

      expect(WaitlistEntry.count).to eq 0
      expect(Rails.logger).to have_received(:error).with(/Cannot record waitlist entry for follower #{follower.id}/)
    end
  end

  context "when follower is present" do
    it "updates the source of the follow and follower_user_id" do
      Follower::CreateService.perform(
        followed_user: user,
        follower_email: deleted_follower.email,
        follower_attributes: {
          source: "welcome-greeter",
          follower_user_id: follower_user.id
        }
      )

      deleted_follower.reload
      expect(deleted_follower.source).to eq("welcome-greeter")
      expect(deleted_follower.follower_user_id).to eq(follower_user.id)
    end

    context "when follower is cancelled" do
      it "uncancels the follower" do
        Follower::CreateService.perform(
          followed_user: user,
          follower_email: deleted_follower.email
        )

        deleted_follower.reload
        expect(deleted_follower.deleted?).to be_falsey
        expect(deleted_follower.confirmed?).to be_falsey
      end
    end

    context "when follower exists in master DB but not in replica" do
      it "reactivates the existing follower" do
        deleted_follower

        # Mock a situation when an existing follower is at first not found because
        # changes have not propagated to replica DB
        allow(user.followers).to receive(:find_by)
                                     .with(email: deleted_follower.email)
                                     .and_return(nil, deleted_follower)

        # At first attempt to save the follower, fail with ActiveRecord::RecordNotUnique
        behaviour = [:raise_once, :then_call_original]
        allow_any_instance_of(Follower).to receive(:save!).and_wrap_original do |m, *args|
          raise(ActiveRecord::RecordNotUnique) if behaviour.shift == :raise_once
          m.call(*args)
        end


        Follower::CreateService.perform(
          followed_user: user,
          follower_email: deleted_follower.email
        )

        deleted_follower.reload
        expect(deleted_follower.deleted?).to be_falsey
      end
    end

    describe "confirmation" do
      context "when follower not confirmed nor cancelled" do
        it "sends the confirmation email again" do
          expect do
            Follower::CreateService.perform(
              followed_user: user,
              follower_email: follower.email,
            )
          end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, follower.id)
        end
      end

      context "when imported from CSV" do
        it "auto-confirms and does not send the confirmation email" do
          expect do
            follower = Follower::CreateService.perform(
              followed_user: user,
              follower_email: "imported@email.com",
              follower_attributes: {
                source: Follower::From::CSV_IMPORT
              }
            )

            expect(follower.confirmed?).to be_truthy
          end.to_not have_enqueued_mail(FollowerMailer, :confirm_follower)

          # Re-importing existing followers should not trigger an email either
          expect do
            follower = Follower::CreateService.perform(
              followed_user: user,
              follower_email: "imported@email.com",
              follower_attributes: {
                source: Follower::From::CSV_IMPORT
              }
            )
            expect(follower.confirmed?).to be_truthy
          end.to_not have_enqueued_mail(FollowerMailer, :confirm_follower)
        end
      end

      context "when follower is not logged in" do
        it "does not auto-confirm and sends the confirmation email" do
          expect do
            follower = Follower::CreateService.perform(
              followed_user: user,
              follower_email: deleted_follower.email
            )
            expect(follower.confirmed?).to be_falsey
          end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, deleted_follower.id)
        end

        it "sends the confirmation email even if follower is confirmed" do
          expect do
            Follower::CreateService.perform(
              followed_user: user,
              follower_email: active_follower.email
            )
          end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, active_follower.id)
        end

        it "does not send the confirmation email if the new email is invalid" do
          expect do
            follower = Follower::CreateService.perform(
              followed_user: user,
              follower_email: active_follower.email,
              follower_attributes: { email: "invalid email" }
            )
            expect(follower.valid?).to eq(false)
          end.not_to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, active_follower.id)
        end
      end

      context "when follower is logged in" do
        it "auto-confirms if logged-in user has confirmed email" do
          confirmed_user = create(:user)

          expect do
            follower = Follower::CreateService.perform(
              followed_user: user,
              follower_email: confirmed_user.email,
              logged_in_user: confirmed_user
            )
            expect(follower.confirmed?).to be_truthy
          end.to_not have_enqueued_mail(FollowerMailer, :confirm_follower)
        end

        it "sends the confirmation email if-logged in user has unconfirmed email" do
          unconfirmed_user = create(:unconfirmed_user)

          expect do
            follower = Follower::CreateService.perform(
              followed_user: user,
              follower_email: unconfirmed_user.email,
              logged_in_user: unconfirmed_user
            )
            expect(follower.confirmed?).to be_falsey
          end.to have_enqueued_mail(FollowerMailer, :confirm_follower).with(user.id, anything)
        end
      end
    end
  end

  context "when follower is not present" do
    it do
      expect do
        Follower::CreateService.perform(
          followed_user: user,
          follower_email: "new@email.com",
          follower_attributes: { source: "welcome-greeter" }
        )
      end.to have_enqueued_mail(FollowerMailer, :confirm_follower)
      follower = Follower.find_by(email: "new@email.com")
      expect(follower.source).to eq("welcome-greeter")
      expect(follower.confirmed?).to be_falsey
    end

    it "does not send the confirmation email if the email is invalid" do
      expect do
        follower = Follower::CreateService.perform(
          followed_user: user,
          follower_email: "invalid email",
          follower_attributes: { source: "welcome-greeter" }
        )
        expect(follower.persisted?).to eq(false)
        expect(follower.valid?).to eq(false)
      end.not_to have_enqueued_mail(FollowerMailer, :confirm_follower)
    end
  end

  # A Follower row is what triggers the "Please confirm your follow request" email,
  # so an inactive seller must not be able to create one. /follow is a bare POST
  # that never loads the storefront, which means a suspended seller whose pages
  # already 404 would otherwise keep making us send mail to arbitrary addresses.
  context "when the followed user is not active" do
    shared_examples "refuses the follow" do
      it "creates no follower and sends no confirmation email" do
        expect do
          expect(
            Follower::CreateService.perform(
              followed_user: user,
              follower_email: "stranger@example.com"
            )
          ).to be_nil
        end.not_to have_enqueued_mail(FollowerMailer, :confirm_follower)

        expect(Follower.find_by(email: "stranger@example.com")).to be_nil
      end

      it "does not revive an existing cancelled follower" do
        deleted_follower

        expect do
          Follower::CreateService.perform(
            followed_user: user,
            follower_email: deleted_follower.email
          )
        end.not_to have_enqueued_mail(FollowerMailer, :confirm_follower)

        expect(deleted_follower.reload.deleted?).to be(true)
      end
    end

    context "when suspended for a TOS violation" do
      before do
        admin = create(:admin_user)
        user.flag_for_tos_violation!(author_id: admin.id, product_id: create(:product, user:).id)
        user.suspend_for_tos_violation!(author_id: admin.id)
      end

      it_behaves_like "refuses the follow"
    end

    context "when suspended for fraud" do
      before do
        admin = create(:admin_user)
        user.flag_for_fraud!(author_id: admin.id)
        user.suspend_for_fraud!(author_id: admin.id)
      end

      it_behaves_like "refuses the follow"
    end

    context "when the account is deleted" do
      before { user.update!(deleted_at: Time.current) }

      it_behaves_like "refuses the follow"
    end
  end

  describe "confirm-rate gate" do
    before { allow_any_instance_of(Follower::ConfirmRateGate).to receive(:status).and_return(:closed) }

    it "refuses a follow that would need a confirmation email and queues the harvester check once" do
      expect(FlagFollowHarvesterJob).to receive(:perform_async).with(user.id).once

      first = described_class.perform(followed_user: user, follower_email: "a@example.com")
      second = described_class.perform(followed_user: user, follower_email: "b@example.com")

      expect(first.errors.full_messages).to eq([described_class::CONFIRM_RATE_GATED_MESSAGE])
      expect(second.errors.full_messages).to eq([described_class::CONFIRM_RATE_GATED_MESSAGE])
      expect(Follower.where(followed_id: user.id)).to be_empty
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "still takes a CSV import, which sends no email" do
      result = described_class.perform(followed_user: user, follower_email: "c@example.com",
                                       follower_attributes: { source: Follower::From::CSV_IMPORT })

      expect(result).to be_confirmed
    end
  end

  describe "confirm-rate warning" do
    before { allow_any_instance_of(Follower::ConfirmRateGate).to receive(:status).and_return(:warning) }

    it "takes the follow and queues the pause warning once" do
      expect(FollowFormPauseWarningJob).to receive(:perform_async).with(user.id).once
      expect(FlagFollowHarvesterJob).not_to receive(:perform_async)

      first = described_class.perform(followed_user: user, follower_email: "a@example.com")
      second = described_class.perform(followed_user: user, follower_email: "b@example.com")

      expect(first).to be_persisted
      expect(second).to be_persisted
      expect(first.errors).to be_empty
    end
  end
end
