# frozen_string_literal: true

require "spec_helper"

describe Purchase::ReassignByEmailService do
  let(:from_email) { "old@example.com" }
  let(:to_email) { "new@example.com" }
  let(:buyer) { create(:user) }
  let(:merchant_account) { create(:merchant_account, user: nil) }

  describe "#perform" do
    context "when both emails are missing or blank" do
      it "returns reason :missing_params when from_email is blank" do
        result = described_class.new(from_email: "", to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:missing_params)
        expect(result.error_message).to eq("Both 'from' and 'to' email addresses are required")
        expect(result.reassigned_purchase_ids).to eq([])
      end

      it "returns reason :missing_params when to_email is blank" do
        result = described_class.new(from_email:, to_email: nil).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:missing_params)
        expect(result.error_message).to eq("Both 'from' and 'to' email addresses are required")
      end
    end

    context "when no purchases match from_email" do
      it "returns reason :not_found" do
        result = described_class.new(from_email: "nobody@example.com", to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:not_found)
        expect(result.error_message).to eq("No purchases found for email: nobody@example.com")
        expect(result.reassigned_purchase_ids).to eq([])
      end
    end

    context "when from_email and to_email match" do
      it "returns reason :no_changes for an exact match" do
        result = described_class.new(from_email: "user@example.com", to_email: "user@example.com").perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:no_changes)
        expect(result.error_message).to eq("from and to emails are the same")
        expect(result.reassigned_purchase_ids).to eq([])
      end

      it "rejects same email case-insensitively" do
        result = described_class.new(from_email: "User@Example.com", to_email: "user@example.com").perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:no_changes)
      end

      it "does not query Purchase or enqueue a receipt when same emails are submitted" do
        expect(Purchase).not_to receive(:where)
        expect(CustomerMailer).not_to receive(:grouped_receipt)

        described_class.new(from_email: "user@example.com", to_email: "user@example.com").perform
      end
    end

    context "when target user exists" do
      let!(:target_user) { create(:user, email: to_email) }
      let!(:purchase1) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:) }
      let!(:purchase2) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:) }

      it "reassigns email and purchaser_id to the target user" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.count).to eq(2)
        expect(purchase1.reload.email).to eq(to_email)
        expect(purchase1.purchaser_id).to eq(target_user.id)
        expect(purchase2.reload.email).to eq(to_email)
        expect(purchase2.purchaser_id).to eq(target_user.id)
      end

      it "transfers subscription ownership to the target user for original subscription purchases" do
        subscription = create(:subscription, user: buyer)
        sub_purchase = create(:purchase, email: from_email, purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)

        described_class.new(from_email:, to_email:).perform

        expect(sub_purchase.reload.email).to eq(to_email)
        expect(subscription.reload.user).to eq(target_user)
      end

      it "does not modify subscription.user when the original-subscription purchase save fails" do
        subscription = create(:subscription, user: buyer)
        sub_purchase = create(:purchase, email: from_email, purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)

        allow_any_instance_of(Purchase).to receive(:save).and_return(false)

        described_class.new(from_email:, to_email:).perform

        expect(subscription.reload.user).to eq(buyer)
        expect(sub_purchase.reload.email).to eq(from_email)
      end

      it "transfers full ownership of an original_purchase that is not in the matched set" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)
        recurring = create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)

        described_class.new(from_email:, to_email:).perform

        expect(original_purchase.reload.email).to eq(to_email)
        expect(original_purchase.purchaser_id).to eq(target_user.id)
        expect(recurring.reload.email).to eq(to_email)
        expect(recurring.purchaser_id).to eq(target_user.id)
        expect(subscription.reload.user).to eq(target_user)
      end

      it "checks a shared unmatched original purchase once for multiple recurring charges" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)
        create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)
        create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)

        service = described_class.new(from_email:, to_email:)
        allow(service).to receive(:payment_fingerprint).and_call_original

        service.perform

        expect(service).to have_received(:payment_fingerprint).with(original_purchase).once
      end

      it "preloads subscriptions and original purchases before the guard checks recurring charges" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:, is_reassignment_locked: true)
        3.times { create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:) }

        subscription_selects = []
        original_purchase_selects = []
        counter = lambda do |_name, _started, _finished, _unique_id, payload|
          sql = payload[:sql]
          next unless sql.start_with?("SELECT")

          subscription_selects << sql if sql.match?(/FROM [`"]subscriptions[`"]/)
          original_purchase_selects << sql if sql.match?(/FROM [`"]purchases[`"]/) && sql.match?(/[`"]purchases[`"]\.[`"]subscription_id[`"]/)
        end

        result = nil
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          result = described_class.new(from_email:, to_email:).perform
        end

        expect(result.reason).to eq(:locked)
        expect(original_purchase.reload.email).to eq("old_original@example.com")
        expect(subscription_selects.size).to eq(1)
        expect(original_purchase_selects.size).to eq(1)
      end

      it "does not modify subscription.user when the original_purchase update fails" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)
        create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)

        allow_any_instance_of(Purchase).to receive(:update).with(hash_including(:email)).and_return(false)

        described_class.new(from_email:, to_email:).perform

        expect(subscription.reload.user).to eq(buyer)
        expect(original_purchase.reload.email).to eq("old_original@example.com")
      end

      it "does not transfer a subscription shared by several recurring rows when the original_purchase update fails" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)
        renewals = 2.times.map { create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:) }

        allow_any_instance_of(Purchase).to receive(:update).with(hash_including(:email)).and_return(false)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.reassigned_purchase_ids).to match_array([purchase1.id, purchase2.id, *renewals.map(&:id)])
        expect(subscription.reload.user).to eq(buyer)
        expect(original_purchase.reload.email).to eq("old_original@example.com")
        expect(original_purchase.purchaser_id).to eq(buyer.id)
      end

      it "clears is_deleted_by_buyer so transferred purchases show in the new library" do
        hidden_purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:, is_deleted_by_buyer: true)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(hidden_purchase.reload.is_deleted_by_buyer).to be(false)
        expect(hidden_purchase.email).to eq(to_email)
      end

      it "clears is_deleted_by_buyer on an unmatched original subscription purchase" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:, is_deleted_by_buyer: true)
        create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)

        described_class.new(from_email:, to_email:).perform

        expect(original_purchase.reload.is_deleted_by_buyer).to be(false)
        expect(original_purchase.email).to eq(to_email)
      end

      it "enqueues a grouped receipt for all reassigned purchases" do
        expect(CustomerMailer).to receive(:grouped_receipt).with(match_array([purchase1.id, purchase2.id])).and_call_original

        described_class.new(from_email:, to_email:).perform
      end
    end

    context "when the recurring rows belong to a gifted membership" do
      let!(:target_user) { create(:user, email: to_email) }
      let(:sender_email) { "gift_sender@example.com" }
      let(:subscription) { create(:subscription, user: buyer) }
      let(:product) { subscription.link }
      let!(:sender_original) do
        create(:purchase, :gift_sender, email: sender_email, purchaser: nil, is_original_subscription_purchase: true, subscription:, link: product, merchant_account:).tap do |purchase|
          purchase.update_column(:card_visual, "**** **** **** 9999")
        end
      end
      let!(:giftee_purchase) do
        create(:purchase, :gift_receiver, email: from_email, purchaser: buyer, subscription:, link: product, merchant_account:).tap do |purchase|
          purchase.update_column(:card_visual, "**** **** **** 1111")
        end
      end
      let!(:gift) { create(:gift, link: product, gifter_email: sender_email, giftee_email: from_email, gifter_purchase: sender_original, giftee_purchase:) }
      let!(:renewals) do
        ["**** **** **** 1111", "**** **** **** 2222", "**** **** **** 3333"].map do |card_visual|
          create(:purchase, email: from_email, purchaser: buyer, subscription:, link: product, merchant_account:).tap do |purchase|
            purchase.update_column(:card_visual, card_visual)
          end
        end
      end

      it "moves the giftee's rows and subscription but leaves the gift sender's original purchase alone" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.reassigned_purchase_ids).to match_array([giftee_purchase.id, *renewals.map(&:id)])
        expect(sender_original.reload.email).to eq(sender_email)
        expect(sender_original.purchaser_id).to be_nil
        expect(giftee_purchase.reload.email).to eq(to_email)
        expect(giftee_purchase.purchaser_id).to eq(target_user.id)
        renewals.each do |renewal|
          expect(renewal.reload.email).to eq(to_email)
          expect(renewal.purchaser_id).to eq(target_user.id)
        end
        expect(subscription.reload.user).to eq(target_user)
        expect(gift.reload.giftee_email).to eq(to_email)
        expect(subscription.email).to eq(target_user.form_email)
      end

      it "does not count the gift sender's card toward the distinct-card guard" do
        service = described_class.new(from_email:, to_email:)
        allow(service).to receive(:payment_fingerprint).and_call_original

        result = service.perform

        expect(result.success?).to be(true)
        expect(result.reason).to be_nil
        expect(service).not_to have_received(:payment_fingerprint).with(sender_original)
      end

      it "keeps renewal routing on the moved giftee email when the destination has no account" do
        target_user.deactivate!

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(subscription.reload.user).to be_nil
        expect(subscription.email).to eq(to_email)
        expect(sender_original.reload.email).to eq(sender_email)
      end

      it "still sweeps an unmatched original that shares the requester's purchaser account" do
        sender_original.update_columns(purchaser_id: buyer.id, card_visual: "**** **** **** 1111")

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(sender_original.reload.email).to eq(to_email)
        expect(sender_original.purchaser_id).to eq(target_user.id)
      end

      it "records the gift and subscription when a callback fails after commit" do
        service = described_class.new(from_email:, to_email:)
        allow_any_instance_of(Subscription).to receive(:committed!).and_raise("callback failed")

        expect { service.perform }.to raise_error("callback failed")

        expect(subscription.reload.user).to eq(target_user)
        expect(gift.reload.giftee_email).to eq(to_email)
        expect(service.undo_record[:subscriptions]).to eq([{ id: subscription.id, user_id: buyer.id }])
        expect(service.undo_record[:gifts].pluck(:id)).to eq([gift.id])
      end

      it "identifies the former recipient through the source purchase history", versioning: true do
        gift = Gift.find_by!(giftee_email: from_email)
        gift.update_columns(giftee_email: from_email.upcase)
        service = described_class.new(from_email:, to_email:)

        service.perform

        entry = service.undo_record.fetch(:gifts).sole
        source = Purchase.find(entry.fetch(:source_purchase_id))
        expect(entry).to eq(id: gift.id, source_purchase_id: source.id)
        expect(source.versions.last.reify.email).to eq(from_email.downcase)
        expect(service.undo_record[:subscriptions]).to eq([{ id: subscription.id, user_id: buyer.id }])
      end

      it "keeps the subscription in place across every shared recurring row when the gift pointer cannot move" do
        target_user.deactivate!
        allow_any_instance_of(Gift).to receive(:update).and_return(false)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.reassigned_purchase_ids).to match_array([giftee_purchase.id, *renewals.map(&:id)])
        expect(subscription.reload.user).to eq(buyer)
        expect(gift.reload.giftee_email).to eq(from_email)
        expect(subscription.email).to eq(buyer.form_email)
        expect(sender_original.reload.email).to eq(sender_email)
      end

      it "leaves the gift pointer in place when the subscription itself does not move" do
        allow_any_instance_of(Subscription).to receive(:update).and_return(false)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(subscription.reload.user).to eq(buyer)
        expect(gift.reload.giftee_email).to eq(from_email)
      end
    end

    context "when a gifted membership changed plan after the gift" do
      let!(:target_user) { create(:user, email: to_email) }
      let(:sender_email) { "gift_sender@example.com" }
      let(:subscription) { create(:subscription, user: buyer) }
      let(:product) { subscription.link }
      let!(:sender_original) do
        create(:purchase, :gift_sender, email: sender_email, purchaser: nil, is_original_subscription_purchase: true, is_archived_original_subscription_purchase: true, subscription:, link: product, merchant_account:).tap do |purchase|
          purchase.update_column(:card_visual, "**** **** **** 9999")
        end
      end
      # Mirrors Subscription#update_current_plan!: the replacement original copies the
      # sender's email and the giftee's account, but not the gift-sender flag.
      let!(:upgraded_original) do
        create(:purchase, email: sender_email, purchaser: buyer, is_original_subscription_purchase: true, subscription:, link: product, merchant_account:).tap do |purchase|
          purchase.update_column(:card_visual, "**** **** **** 1111")
        end
      end
      let!(:giftee_purchase) do
        create(:purchase, :gift_receiver, email: from_email, purchaser: buyer, subscription:, link: product, merchant_account:).tap do |purchase|
          purchase.update_column(:card_visual, "**** **** **** 1111")
        end
      end
      let!(:gift) { create(:gift, link: product, gifter_email: sender_email, giftee_email: from_email, gifter_purchase: sender_original, giftee_purchase:) }
      let!(:renewal) do
        create(:purchase, email: from_email, purchaser: buyer, subscription: subscription.reload, link: product, merchant_account:).tap do |purchase|
          purchase.update_column(:card_visual, "**** **** **** 1111")
        end
      end

      it "moves the gift pointer with the giftee's rows and leaves the sender's archived original alone" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.reassigned_purchase_ids).to match_array([upgraded_original.id, giftee_purchase.id, renewal.id])
        expect(subscription.reload.user).to eq(target_user)
        expect(gift.reload.giftee_email).to eq(to_email)
        expect(upgraded_original.reload.email).to eq(to_email)
        expect(upgraded_original.purchaser_id).to eq(target_user.id)
        expect(sender_original.reload.email).to eq(sender_email)
        expect(sender_original.purchaser_id).to be_nil
      end

      it "routes renewal emails to the moved giftee email when the destination has no account" do
        target_user.deactivate!

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(subscription.reload.user).to be_nil
        expect(gift.reload.giftee_email).to eq(to_email)
        expect(subscription.email).to eq(to_email)
        expect(upgraded_original.reload.email).to eq(to_email)
        expect(sender_original.reload.email).to eq(sender_email)
      end

      it "moves the subscription through the gift alone when no row involved has a purchaser account" do
        target_user.deactivate!
        subscription.update_column(:user_id, nil)
        [upgraded_original, giftee_purchase, renewal].each { |purchase| purchase.update_column(:purchaser_id, nil) }

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.reassigned_purchase_ids).to match_array([giftee_purchase.id, renewal.id])
        expect(gift.reload.giftee_email).to eq(to_email)
        expect(subscription.reload.email).to eq(to_email)
        expect(upgraded_original.reload.email).to eq(sender_email)
        expect(sender_original.reload.email).to eq(sender_email)
      end
    end

    context "when a non-gift original purchase cannot be matched to the requester" do
      let!(:target_user) { create(:user, email: to_email) }
      let!(:plain_purchase) { create(:purchase, email: from_email, purchaser: nil, merchant_account:) }
      let(:subscription) { create(:subscription, user: nil) }
      let!(:original_purchase) { create(:purchase, email: "old_original@example.com", purchaser: nil, is_original_subscription_purchase: true, subscription:, merchant_account:) }
      let!(:renewals) { 2.times.map { create(:purchase, email: from_email, purchaser: nil, subscription:, merchant_account:) } }

      it "refuses the whole batch for manual review without moving any row" do
        expect(CustomerMailer).not_to receive(:grouped_receipt)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:ambiguous_ownership)
        expect(result.error_message).to eq("A subscription's original purchase could not be matched to this email and requires manual review")
        expect(result.reassigned_purchase_ids).to eq([])
        expect(plain_purchase.reload.email).to eq(from_email)
        renewals.each { |renewal| expect(renewal.reload.email).to eq(from_email) }
        expect(original_purchase.reload.email).to eq("old_original@example.com")
        expect(original_purchase.purchaser_id).to be_nil
        expect(subscription.reload.user).to be_nil
      end

      it "does not treat two missing purchaser accounts as shared ownership even with confirmed_override" do
        result = described_class.new(from_email:, to_email:, confirmed_override: true).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:ambiguous_ownership)
        expect(original_purchase.reload.email).to eq("old_original@example.com")
      end

      it "still refuses when only the recurring rows carry a purchaser account" do
        subscription.update_column(:user_id, buyer.id)
        renewals.each { |renewal| renewal.update_column(:purchaser_id, buyer.id) }

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:ambiguous_ownership)
        expect(subscription.reload.user).to eq(buyer)
        renewals.each { |renewal| expect(renewal.reload.email).to eq(from_email) }
      end
    end

    context "when no purchases save successfully" do
      let!(:target_user) { create(:user, email: to_email) }
      let!(:purchase) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:) }

      it "returns reason :no_changes and does not enqueue a grouped receipt" do
        allow_any_instance_of(Purchase).to receive(:save).and_return(false)
        expect(CustomerMailer).not_to receive(:grouped_receipt)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:no_changes)
        expect(result.error_message).to eq("No purchases were reassigned")
        expect(result.reassigned_purchase_ids).to eq([])
      end
    end

    context "when target user does not exist" do
      let!(:purchase) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:) }

      it "still reassigns the email but sets purchaser_id to nil" do
        result = described_class.new(from_email:, to_email: "nobody-new@example.com").perform

        expect(result.success?).to be(true)
        expect(purchase.reload.email).to eq("nobody-new@example.com")
        expect(purchase.purchaser_id).to be_nil
      end

      it "clears the subscription user for original subscription purchases" do
        subscription = create(:subscription, user: buyer)
        sub_purchase = create(:purchase, email: from_email, purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)

        described_class.new(from_email:, to_email: "nobody-new@example.com").perform

        expect(sub_purchase.reload.purchaser_id).to be_nil
        expect(subscription.reload.user).to be_nil
      end
    end

    context "when the to_email belongs only to a soft-deleted user" do
      let!(:deleted_user) { create(:user, email: to_email).tap(&:deactivate!) }
      let!(:purchase) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:) }

      it "treats the email as having no target user and reassigns with purchaser_id nil" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(purchase.reload.email).to eq(to_email)
        expect(purchase.purchaser_id).to be_nil
      end
    end

    context "when a matched purchase is reassignment-locked" do
      let!(:target_user) { create(:user, email: to_email) }
      let!(:unlocked_purchase) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:) }
      let!(:locked_purchase) { create(:purchase, email: from_email, purchaser: buyer, merchant_account:, is_reassignment_locked: true) }

      it "refuses the whole batch without mutating any purchase" do
        expect(CustomerMailer).not_to receive(:grouped_receipt)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:locked)
        expect(result.error_message).to eq("One or more purchases are under review and cannot be reassigned")
        expect(result.reassigned_purchase_ids).to eq([])
        expect(unlocked_purchase.reload.email).to eq(from_email)
        expect(locked_purchase.reload.email).to eq(from_email)
      end
    end

    context "when purchases span too many distinct cards" do
      let!(:target_user) { create(:user, email: to_email) }

      before do
        ["**** **** **** 1111", "**** **** **** 2222", "**** **** **** 3333", "**** **** **** 4444"].each do |card_visual|
          purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
          purchase.update_column(:card_visual, card_visual)
        end
      end

      it "refuses with reason :fingerprint_anomaly and does not mutate purchases" do
        expect(CustomerMailer).not_to receive(:grouped_receipt)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:fingerprint_anomaly)
        expect(result.error_message).to eq("This reassignment spans an unusual number of distinct payment methods and requires manual review")
        expect(result.reassigned_purchase_ids).to eq([])
        expect(Purchase.where(email: from_email).count).to eq(4)
      end

      it "allows the high-card-diversity move when confirmed_override is true" do
        result = described_class.new(from_email:, to_email:, confirmed_override: true).perform

        expect(result.success?).to be(true)
        expect(result.count).to eq(4)
        expect(Purchase.where(email: from_email).count).to eq(0)
      end
    end

    context "when the destination has already paid with some of the payment methods", versioning: true do
      let!(:target_user) { create(:user, email: to_email) }

      def create_paid_purchase(email:, card_visual:, stripe_fingerprint: nil, **attributes)
        create(:purchase, email:, merchant_account:, **attributes).tap do |purchase|
          purchase.update_columns(card_visual:, stripe_fingerprint:)
        end
      end

      before do
        create_paid_purchase(email: from_email, card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_1111")
        create_paid_purchase(email: from_email, card_visual: "**** **** **** 2222", stripe_fingerprint: "fp_2222")
        create_paid_purchase(email: from_email, card_visual: "**** **** **** 3333", stripe_fingerprint: "fp_3333")
        create_paid_purchase(email: from_email, card_visual: "payer@example.com", card_type: CardType::PAYPAL, stripe_fingerprint: "paypal_1")
      end

      def expect_fingerprint_anomaly
        result = described_class.new(from_email:, to_email:).perform

        expect(result.reason).to eq(:fingerprint_anomaly)
        expect(Purchase.where(email: from_email).count).to eq(4)
      end

      it "skips the destination history when the source uses at most three payment methods" do
        Purchase.find_by!(email: from_email, stripe_fingerprint: "fp_3333").update_columns(card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_1111")
        service = described_class.new(from_email:, to_email:)
        expect(service).not_to receive(:destination_payment_identities)

        expect(service.perform.success?).to be(true)
      end

      it "does not match a generic PayPal label" do
        Purchase.find_by!(email: from_email, card_type: CardType::PAYPAL).update_column(:card_visual, "PayPal")
        create_paid_purchase(email: to_email, card_visual: "PayPal", card_type: CardType::PAYPAL)

        expect_fingerprint_anomaly
      end

      it "does not count a card the destination paid with" do
        create_paid_purchase(email: to_email, card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_1111")

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.count).to eq(4)
      end

      it "does not count a PayPal payer the destination paid with" do
        create_paid_purchase(email: to_email, card_visual: "Payer@example.com", card_type: CardType::PAYPAL, stripe_fingerprint: "paypal_2")

        expect(described_class.new(from_email:, to_email:).perform.success?).to be(true)
      end

      it "does not treat the UPI label as a shared payer" do
        Purchase.find_by!(email: from_email, card_visual: "payer@example.com").update_columns(card_type: CardType::UPI, card_visual: "UPI", stripe_fingerprint: nil)
        create_paid_purchase(email: to_email, card_type: CardType::UPI, card_visual: "UPI")

        expect_fingerprint_anomaly
      end

      it "requires a PayPal purchase to match a PayPal payer email" do
        create_paid_purchase(email: to_email, card_visual: "payer@example.com", card_type: CardType::UNKNOWN)

        expect_fingerprint_anomaly
      end

      it "moves a library whose payment methods were all used by the destination" do
        %w[1111 2222 3333].each do |last_four|
          create_paid_purchase(email: to_email, card_visual: "**** **** **** #{last_four}", stripe_fingerprint: "fp_#{last_four}")
        end
        create_paid_purchase(email: to_email, card_visual: "payer@example.com", card_type: CardType::PAYPAL, stripe_fingerprint: "paypal_1")

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.count).to eq(4)
      end

      it "allows exactly the maximum once several shared payment methods are left out" do
        create_paid_purchase(email: from_email, card_visual: "**** **** **** 5555", stripe_fingerprint: "fp_5555")
        %w[1111 2222].each do |last_four|
          create_paid_purchase(email: to_email, card_visual: "**** **** **** #{last_four}", stripe_fingerprint: "fp_#{last_four}")
        end

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.count).to eq(5)
      end

      it "still refuses when more than the maximum remain" do
        create_paid_purchase(email: from_email, card_visual: "**** **** **** 5555", stripe_fingerprint: "fp_5555")
        create_paid_purchase(email: to_email, card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_1111")

        expect(described_class.new(from_email:, to_email:).perform.reason).to eq(:fingerprint_anomaly)
      end

      it "counts a different card that shares the last 4 digits" do
        create_paid_purchase(email: to_email, card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_other")

        expect_fingerprint_anomaly
      end

      it "counts a card without a processor fingerprint" do
        Purchase.where(email: from_email, stripe_fingerprint: "fp_1111").update_all(stripe_fingerprint: nil)
        create_paid_purchase(email: to_email, card_visual: "**** **** **** 1111")

        expect_fingerprint_anomaly
      end

      it "ignores failed, free, refunded and disputed destination purchases" do
        shared_card = { email: to_email, card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_1111" }
        create_paid_purchase(**shared_card).update_columns(purchase_state: "failed")
        create_paid_purchase(**shared_card).update_columns(price_cents: 0)
        create_paid_purchase(**shared_card).update_columns(stripe_refunded: true)
        create_paid_purchase(**shared_card).update_columns(chargeback_date: Time.current)

        expect_fingerprint_anomaly
      end

      it "ignores destination purchases that were moved from another email" do
        moved = create_paid_purchase(email: "third@example.com", card_visual: "**** **** **** 1111", stripe_fingerprint: "fp_1111")
        moved.update!(email: to_email)

        expect_fingerprint_anomaly
      end
    end

    describe "#undo_record" do
      let(:buyer) { create(:user) }
      let(:target_user) { create(:user, email: to_email) }

      before { target_user }

      it "records the move when a callback fails after commit" do
        purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
        service = described_class.new(from_email:, to_email:)
        allow_any_instance_of(Purchase).to receive(:sync_inventory_counter_cache_for_state_change).and_raise("callback failed")

        expect { service.perform }.to raise_error("callback failed")

        expect(purchase.reload.purchaser).to eq(target_user)
        expect(service.undo_record[:purchases]).to eq([{ id: purchase.id, purchaser_id: buyer.id, is_deleted_by_buyer: false }])
      end

      it "records a swept original when a callback fails after commit" do
        subscription = create(:subscription, user: buyer)
        original = create(:purchase, email: "older@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)
        create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)
        service = described_class.new(from_email:, to_email:)
        allow_any_instance_of(Purchase).to receive(:sync_inventory_counter_cache_for_state_change).and_raise("callback failed")

        expect { service.perform }.to raise_error("callback failed")

        expect(original.reload.purchaser).to eq(target_user)
        expect(service.undo_record[:purchases].pluck(:id)).to eq([original.id])
      end

      it "does not record a move that rolls back" do
        purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
        service = described_class.new(from_email:, to_email:)
        allow_any_instance_of(Purchase).to receive(:before_committed!).and_raise("commit failed")

        expect { service.perform }.to raise_error("commit failed")

        expect(purchase.reload.purchaser).to eq(buyer)
        expect(service.undo_record).to eq({})
      end

      it "lists each moved purchase with its previous owner and visibility" do
        visible = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
        hidden = create(:purchase, email: from_email, purchaser: nil, is_deleted_by_buyer: true, merchant_account:)
        service = described_class.new(from_email:, to_email:)

        result = service.perform

        expect(service.undo_record).to eq(
          purchases: [
            { id: visible.id, purchaser_id: buyer.id, is_deleted_by_buyer: false },
            { id: hidden.id, purchaser_id: nil, is_deleted_by_buyer: true }
          ]
        )
        expect(service.undo_record[:purchases].pluck(:id)).to match_array(result.reassigned_purchase_ids)
      end

      it "includes a swept original purchase and its subscription" do
        subscription = create(:subscription, user: buyer)
        original = create(:purchase, email: "older@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:)
        recurring = create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)
        service = described_class.new(from_email:, to_email:)

        service.perform

        expect(service.undo_record[:purchases].pluck(:id)).to match_array([original.id, recurring.id])
        expect(service.undo_record[:purchases].pluck(:purchaser_id).uniq).to eq([buyer.id])
        expect(service.undo_record[:subscriptions]).to eq([{ id: subscription.id, user_id: buyer.id }])
      end

      it "records an unclaimed member attached by the bundle save without adding it to the receipt" do
        bundle = create(:product, :bundle)
        purchase = create(:purchase, link: bundle, seller: bundle.user, email: from_email, purchaser: buyer, is_bundle_purchase: true)
        member = create(:purchase, link: create(:product, user: bundle.user), seller: bundle.user, email: to_email, purchaser: nil, is_deleted_by_buyer: true)
        create(:bundle_product_purchase, bundle_purchase: purchase, product_purchase: member)
        service = described_class.new(from_email:, to_email:)

        result = service.perform

        expect(member.reload.purchaser).to eq(target_user)
        expect(result.reassigned_purchase_ids).to eq([purchase.id])
        expect(service.undo_record[:purchases]).to contain_exactly(
          { id: purchase.id, purchaser_id: buyer.id, is_deleted_by_buyer: false },
          { id: member.id, purchaser_id: nil, is_deleted_by_buyer: true }
        )
      end

      it "omits a subscription that already belongs to the destination" do
        subscription = create(:subscription, user: target_user)
        purchase = create(:purchase, email: from_email, purchaser: buyer, subscription:, is_original_subscription_purchase: true, merchant_account:)
        service = described_class.new(from_email:, to_email:)

        expect(service.perform.reassigned_purchase_ids).to eq([purchase.id])
        expect(subscription.reload.user).to eq(target_user)
        expect(service.undo_record).not_to have_key(:subscriptions)
      end

      it "leaves out rows that were not saved" do
        create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
        allow_any_instance_of(Purchase).to receive(:save).and_return(false)
        service = described_class.new(from_email:, to_email:)

        service.perform

        expect(service.undo_record).to eq({})
      end

      it "is empty when the move is refused" do
        %w[1111 2222 3333 4444].each do |last_four|
          create(:purchase, email: from_email, merchant_account:).update_column(:card_visual, "**** **** **** #{last_four}")
        end
        service = described_class.new(from_email:, to_email:)

        expect(service.perform.reason).to eq(:fingerprint_anomaly)
        expect(service.undo_record).to eq({})
      end
    end

    context "when purchases use a normal one-to-two card library" do
      let!(:target_user) { create(:user, email: to_email) }

      before do
        ["**** **** **** 1111", "**** **** **** 1111", "**** **** **** 2222"].each do |card_visual|
          purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
          purchase.update_column(:card_visual, card_visual)
        end
      end

      it "does not trip the fingerprint guard" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(true)
        expect(result.count).to eq(3)
      end
    end

    context "when purchases span too many distinct non-card payment methods" do
      let!(:target_user) { create(:user, email: to_email) }

      before do
        ["paypal-a@example.com", "paypal-b@example.com", "paypal-c@example.com", "paypal-d@example.com"].each do |visual|
          purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
          purchase.update_column(:card_visual, visual)
        end
      end

      it "refuses with reason :fingerprint_anomaly for distinct non-card visuals" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:fingerprint_anomaly)
      end
    end

    context "when purchases span distinct non-card visuals containing digits" do
      let!(:target_user) { create(:user, email: to_email) }

      before do
        ["buyer2024-a@example.com", "buyer2024-b@example.com", "buyer2024-c@example.com", "buyer2024-d@example.com"].each do |visual|
          purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
          purchase.update_column(:card_visual, visual)
        end
      end

      it "does not collapse numeric PayPal emails into a single card fingerprint" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:fingerprint_anomaly)
      end
    end

    context "when non-card payment visuals contain a card-like line" do
      let!(:target_user) { create(:user, email: to_email) }

      before do
        ["paypal-a@example.com", "paypal-b@example.com", "paypal-c@example.com", "paypal-d@example.com"].each do |visual|
          purchase = create(:purchase, email: from_email, purchaser: buyer, merchant_account:)
          purchase.update_column(:card_visual, "#{visual}\n**** **** **** 1234")
        end
      end

      it "does not collapse the multi-line visuals into the same card fingerprint" do
        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:fingerprint_anomaly)
      end
    end

    context "when a locked original subscription purchase is not in the matched set" do
      let!(:target_user) { create(:user, email: to_email) }

      it "refuses the batch because a mutable purchase is locked" do
        subscription = create(:subscription, user: buyer)
        original_purchase = create(:purchase, email: "old_original@example.com", purchaser: buyer, is_original_subscription_purchase: true, subscription:, merchant_account:, is_reassignment_locked: true)
        recurring = create(:purchase, email: from_email, purchaser: buyer, subscription:, merchant_account:)

        result = described_class.new(from_email:, to_email:).perform

        expect(result.success?).to be(false)
        expect(result.reason).to eq(:locked)
        expect(recurring.reload.email).to eq(from_email)
        expect(original_purchase.reload.email).to eq("old_original@example.com")
      end
    end
  end
end
