# frozen_string_literal: true

describe CreateStripeApplePayDomainWorker, :vcr do
  describe "#perform" do
    before do
      @user = create(:user, username: "sampleusername")
      allow(Subdomain).to receive(:from_username).and_return("sampleusername.gumroad.dev")
      allow(Rails.env).to receive(:test?).and_return(false)
    end

    it "creates Stripe::ApplePayDomain and persists StripeApplePayDomain" do
      described_class.new.perform(@user.id)
      expect(StripeApplePayDomain.last.stripe_id).to match(/apwc/)
      expect(StripeApplePayDomain.last.domain).to eq("sampleusername.gumroad.dev")
      expect(StripeApplePayDomain.last.user_id).to eq(@user.id)
    end

    it "skips a registration if the user creation rolled back", vcr: false do
      expect(Stripe::ApplePayDomain).not_to receive(:create)
      expect(StripeConnectPaymentMethodDomainRegistration).not_to receive(:register)

      described_class.new.perform(-1)
    end

    it "keeps the platform registration when the connected-account API needs a retry", vcr: false do
      allow(Stripe::ApplePayDomain).to receive(:create).and_return(double(id: "apwc_new"))
      allow(StripeConnectPaymentMethodDomainRegistration).to receive(:register).and_raise(
        Stripe::APIConnectionError.new("Connected account unavailable")
      )

      expect { described_class.new.perform(@user.id) }.to raise_error(Stripe::APIConnectionError)
      expect(StripeApplePayDomain.find_by(domain: "sampleusername.gumroad.dev")&.user_id).to eq(@user.id)
    end

    # No HTTP from here on: the domain index is the case under test, and Stripe is stubbed out.
    context "when the host already has a row", vcr: false do
      before { allow(Stripe::ApplePayDomain).to receive(:retrieve) { |stripe_id| double(id: stripe_id) } }

      it "takes the registration over from the account that used to hold the username" do
        previous_owner = create(:user, username: "reusedseller")
        StripeApplePayDomain.create!(
          user: previous_owner,
          domain: "sampleusername.gumroad.dev",
          stripe_id: "apwc_existing"
        )
        expect(Stripe::ApplePayDomain).not_to receive(:create)

        expect { described_class.new.perform(@user.id) }.not_to raise_error
        expect(StripeApplePayDomain.find_by(domain: "sampleusername.gumroad.dev").user_id).to eq(@user.id)
      end

      it "leaves its own registration untouched" do
        StripeApplePayDomain.create!(user: @user, domain: "sampleusername.gumroad.dev", stripe_id: "apwc_own")
        expect(Stripe::ApplePayDomain).not_to receive(:create)
        expect(StripeConnectPaymentMethodDomainRegistration).to receive(:register)
          .with(user: have_attributes(id: @user.id), domain: "sampleusername.gumroad.dev")

        expect { described_class.new.perform(@user.id) }.not_to raise_error
        expect(StripeApplePayDomain.find_by(domain: "sampleusername.gumroad.dev").stripe_id).to eq("apwc_own")
      end

      it "restores a reclaimed domain when Stripe deleted it but the response timed out" do
        domain = "sampleusername.gumroad.dev"
        StripeApplePayDomain.create!(user: @user, domain:, stripe_id: "apwc_deleted")
        allow(Stripe::ApplePayDomain).to receive(:retrieve).with("apwc_deleted").and_raise(
          Stripe::InvalidRequestError.new("No such domain", "domain", http_status: 404, code: "resource_missing")
        )
        expect(Stripe::ApplePayDomain).to receive(:create).with(domain_name: domain).and_return(double(id: "apwc_restored"))

        described_class.new.perform(@user.id)
        DeleteStripeApplePayDomainWorker.new.perform(@user.id, domain)

        expect(StripeApplePayDomain.find_by!(domain:).stripe_id).to eq("apwc_restored")
      end

      it "keeps the host registered when the previous owner's delete job runs afterwards" do
        previous_owner = create(:user, username: "reusedseller")
        StripeApplePayDomain.create!(
          user: previous_owner,
          domain: "sampleusername.gumroad.dev",
          stripe_id: "apwc_existing"
        )

        described_class.new.perform(@user.id)

        expect(Stripe::ApplePayDomain).not_to receive(:delete)
        DeleteStripeApplePayDomainWorker.new.perform(previous_owner.id, "sampleusername.gumroad.dev")

        expect(StripeApplePayDomain.find_by(domain: "sampleusername.gumroad.dev")&.user_id).to eq(@user.id)
      end

      it "raises for a retry and leaves the row alone when Stripe does not say the registration is gone" do
        previous_owner = create(:user, username: "reusedseller")
        StripeApplePayDomain.create!(user: previous_owner, domain: "sampleusername.gumroad.dev", stripe_id: "apwc_existing")
        expect(Stripe::ApplePayDomain).not_to receive(:create)

        [
          Stripe::APIConnectionError.new("Timed out connecting to Stripe"),
          Stripe::InvalidRequestError.new("Invalid request", "domain", http_status: 400, code: "parameter_invalid"),
        ].each do |error|
          allow(Stripe::ApplePayDomain).to receive(:retrieve).with("apwc_existing").and_raise(error)

          expect { described_class.new.perform(@user.id) }.to raise_error(error.class)
          expect(StripeApplePayDomain.where(domain: "sampleusername.gumroad.dev").pluck(:user_id, :stripe_id))
            .to eq([[previous_owner.id, "apwc_existing"]])
        end
      end
    end

    context "when a concurrent create inserts the host's row first", vcr: false do
      before do
        concurrent_holder = create(:user, username: "concurrentseller")
        allow(Stripe::ApplePayDomain).to receive(:retrieve) { |stripe_id| double(id: stripe_id) }
        allow(Stripe::ApplePayDomain).to receive(:create) do
          @concurrent_row = StripeApplePayDomain.create!(
            user: concurrent_holder,
            domain: "sampleusername.gumroad.dev",
            stripe_id: "apwc_concurrent"
          )
          double(id: "apwc_own")
        end
      end

      it "claims that row for this account" do
        expect { described_class.new.perform(@user.id) }.not_to raise_error
        expect(StripeApplePayDomain.find_by(domain: "sampleusername.gumroad.dev").user_id).to eq(@user.id)
      end

      it "raises for a retry when a delete has removed that row before it can be claimed" do
        allow(StripeApplePayDomain).to receive(:create).and_wrap_original do |original, *args|
          original.call(*args)
        ensure
          @concurrent_row.destroy!
        end

        expect { described_class.new.perform(@user.id) }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "raises for a retry when Stripe no longer has that row's registration" do
        allow(Stripe::ApplePayDomain).to receive(:retrieve).with("apwc_concurrent").and_raise(
          Stripe::InvalidRequestError.new("No such apple_pay_domain: 'apwc_concurrent'", "domain", http_status: 404, code: "resource_missing")
        )

        expect { described_class.new.perform(@user.id) }.to raise_error(ActiveRecord::RecordNotUnique)
        expect(StripeApplePayDomain.exists?(domain: "sampleusername.gumroad.dev")).to be(false)
      end
    end
  end

  describe "when the retries are exhausted" do
    let(:unsupported_claims) { /stripe_apple_pay_domains|wallet|Stripe error|Re-running|registers the domain/i }

    it "notifies with the user and enqueued domain without asserting a cause or recovery" do
      message = nil
      allow(ErrorNotifier).to receive(:notify) { |notified| message = notified }

      described_class.sidekiq_retries_exhausted_block.call(
        { "args" => [1234, "seller.example.com"] },
        StandardError.new("synthetic failure")
      )

      expect(message).to eq(
        "CreateStripeApplePayDomainWorker exhausted Sidekiq retries for user 1234 (domain seller.example.com). " \
        "Inspect the dead job for the error and the registration state before retrying."
      )
      expect(message).not_to match(unsupported_claims)
    end

    it "reports the domain as unknown when the enqueued job carried none" do
      message = nil
      allow(ErrorNotifier).to receive(:notify) { |notified| message = notified }

      described_class.sidekiq_retries_exhausted_block.call(
        { "args" => [1234] },
        StandardError.new("synthetic failure")
      )

      expect(message).to eq(
        "CreateStripeApplePayDomainWorker exhausted Sidekiq retries for user 1234 (domain unknown). " \
        "Inspect the dead job for the error and the registration state before retrying."
      )
      expect(message).not_to match(unsupported_claims)
    end
  end
end
