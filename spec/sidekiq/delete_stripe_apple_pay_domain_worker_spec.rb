# frozen_string_literal: true

describe DeleteStripeApplePayDomainWorker, :vcr do
  describe "#perform" do
    before do
      @user = create(:user)
      @domain = "sampleusername.gumroad.dev"
    end

    it "deletes StripeApplePayDomain record when record exists on Stripe" do
      response = Stripe::ApplePayDomain.create(domain_name: @domain)
      StripeApplePayDomain.create!(user_id: @user.id, domain: @domain, stripe_id: response.id)
      expect(StripeConnectPaymentMethodDomainRegistration).to receive(:disable)
        .with(user: have_attributes(id: @user.id), domain: @domain)
      described_class.new.perform(@user.id, @domain)
      expect(StripeApplePayDomain.count).to eq(0)
    end

    it "deletes StripeApplePayDomain record when record doesn't exist on Stripe" do
      StripeApplePayDomain.create!(user_id: @user.id, domain: @domain, stripe_id: "random_stripe_id")
      described_class.new.perform(@user.id, @domain)
      expect(StripeApplePayDomain.count).to eq(0)
    end

    it "keeps both registrations if the seller has reclaimed the name", vcr: false do
      @user.update!(username: "reclaimedseller")
      domain = @user.subdomain
      record = StripeApplePayDomain.create!(user: @user, domain:, stripe_id: "apwc_current")
      expect(Stripe::ApplePayDomain).not_to receive(:delete)
      expect(StripeConnectPaymentMethodDomainRegistration).not_to receive(:disable)

      described_class.new.perform(@user.id, domain)

      expect(record.reload.domain).to eq(domain)
    end

    it "removes the platform row even if disabling the connected-account host needs a retry", vcr: false do
      StripeApplePayDomain.create!(user_id: @user.id, domain: @domain, stripe_id: "apwc_old")
      allow(Stripe::ApplePayDomain).to receive(:delete).and_return(double(deleted: true))
      allow(StripeConnectPaymentMethodDomainRegistration).to receive(:disable).and_raise(
        Stripe::APIConnectionError.new("Connected account unavailable")
      )

      expect { described_class.new.perform(@user.id, @domain) }.to raise_error(Stripe::APIConnectionError)
      expect(StripeApplePayDomain.find_by(domain: @domain)).to be_nil
    end
  end
end
