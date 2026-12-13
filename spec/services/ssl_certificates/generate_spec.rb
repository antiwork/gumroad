# frozen_string_literal: true

require "spec_helper"

describe SslCertificates::Generate do
  before do
    stub_const("SslCertificates::Base::CONFIG_FILE",
               File.join(Rails.root, "spec", "support", "fixtures", "ssl_certificates.yml.erb"))

    @custom_domain = create(:custom_domain, domain: "www.example.com")
    @obj = SslCertificates::Generate.new(@custom_domain)
  end

  it "inherits from SslCertificates::Base" do
    expect(described_class).to be < SslCertificates::Base
  end

  describe "#hourly_rate_limit_reached?" do
    before do
      allow_any_instance_of(described_class).to receive(:rate_limit).and_return(1)
      create(:custom_domain, domain: "www.example-1.com").set_ssl_certificate_issued_at!
    end

    context "when hourly limit is not reached" do
      it "returns false" do
        expect(@obj.send(:hourly_rate_limit_reached?)).to eq false
      end
    end

    context "when hourly limit is reached" do
      context "when there are no deleted domains" do
        before do
          create(:custom_domain, domain: "www.example-2.com").set_ssl_certificate_issued_at!
        end

        it "returns true" do
          expect(@obj.send(:hourly_rate_limit_reached?)).to eq true
        end
      end

      context "when there are deleted domains" do
        before do
          create(:custom_domain, domain: "www.example-2.com").set_ssl_certificate_issued_at!
          custom_domain_3 = create(:custom_domain, domain: "www.example-3.com")
          custom_domain_3.set_ssl_certificate_issued_at!
          custom_domain_3.mark_deleted!
        end

        it "returns true" do
          expect(@obj.send(:hourly_rate_limit_reached?)).to eq true
        end
      end
    end
  end

  describe "#can_order_certificates?" do
    context "with a valid certificate" do
      before do
        allow_any_instance_of(CustomDomainVerificationService).to receive(:domains_resolving_to_gumroad).and_return([])
      end

      it "returns false when the domain already has a valid certificate" do
        @custom_domain.set_ssl_certificate_issued_at!
        expect(@obj.send(:can_order_certificates?)).to eq [false, "Has valid certificate"]
      end
    end

    # A name that started resolving after the row's certificate was issued (www
    # CNAME added later) has no certificate of its own, and the row's timestamp
    # cannot show that — ordering for it has to stay possible.
    context "when the row's certificate is fresh but a resolving name has none" do
      before do
        @custom_domain.set_ssl_certificate_issued_at!
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .with("example.com").and_return(true)
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .with("www.example.com").and_return(false)
      end

      it "orders a certificate instead of reporting a valid one" do
        expect(@obj.send(:can_order_certificates?)).to eq true
      end
    end

    context "when the row's certificate is fresh and every resolving name has one" do
      before do
        @custom_domain.set_ssl_certificate_issued_at!
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .and_return(true)
      end

      it "returns false when the domain already has a valid certificate" do
        expect(@obj.send(:can_order_certificates?)).to eq [false, "Has valid certificate"]
      end
    end

    context "when the row's certificate is due for renewal" do
      before do
        @custom_domain.ssl_certificate_issued_at = (@obj.renew_in + 1.day).ago
        @custom_domain.save!
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        # An unexpired certificate on every name must not suppress the renewal:
        # the fanout only reaches here once the row is older than renew_in.
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .and_return(true)
      end

      it "still orders certificates" do
        expect(@obj.send(:can_order_certificates?)).to eq true
      end
    end

    context "when the certificate state of a resolving name cannot be read" do
      before do
        @custom_domain.set_ssl_certificate_issued_at!
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .and_raise(Seahorse::Client::NetworkingError.new(StandardError.new("s3 unavailable")))
      end

      it "keeps the no-op instead of ordering blind" do
        expect(@obj.send(:can_order_certificates?)).to eq [false, "Has valid certificate"]
      end
    end

    context "when one resolving name cannot be read and another definitely has no certificate" do
      before do
        @custom_domain.set_ssl_certificate_issued_at!
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .with("example.com")
          .and_raise(Seahorse::Client::NetworkingError.new(StandardError.new("s3 unavailable")))
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .with("www.example.com").and_return(false)
      end

      it "still orders for the name that has none" do
        expect(@obj.send(:can_order_certificates?)).to eq true
      end
    end

    context "when the domain is invalid" do
      before do
        @custom_domain.domain = "test_store.example.com"
        @custom_domain.save(validate: false)
      end

      it "returns false with an error message" do
        expect(@obj.send(:can_order_certificates?)).to eq [false, "Invalid domain"]
      end
    end

    context "when a persisted domain contains an empty label (consecutive dots)" do
      # Records like "example..com" were saved before the empty-label
      # validation existed. Let's Encrypt rejects such names outright
      # (Acme::Client::Error::RejectedIdentifier: "Domain name can not have
      # two dots in a row"), so ordering a certificate for them can never
      # succeed — the guard must skip them instead of letting the job fail
      # and alert forever (Sentry GUMROAD-VW).
      before do
        @custom_domain.domain = "domains.example..com"
        @custom_domain.save(validate: false)
      end

      it "returns false with an error message" do
        expect(@obj.send(:can_order_certificates?)).to eq [false, "Invalid domain"]
      end
    end

    context "when the hourly limit is reached" do
      it "returns false when the hourly rate limit is reached" do
        custom_domains_double = double("custom_domains collection")
        allow(CustomDomain).to receive(:certificates_younger_than).with(@obj.send(:rate_limit_hours)).and_return(custom_domains_double)
        allow(custom_domains_double).to receive(:count).and_return(@obj.send(:rate_limit) + 1)

        expect(@obj.send(:can_order_certificates?)).to eq [false, "Hourly limit reached"]
      end
    end

    describe "DNS resolution check" do
      before do
        allow_any_instance_of(CustomDomainVerificationService).to receive(:domains_resolving_to_gumroad).and_return([])
      end

      it "returns false when no domains resolve to Gumroad" do
        expect(@obj.send(:can_order_certificates?)).to eq [false, "No domains resolve to Gumroad"]
      end

      it "backs off orders so the renewal fanout can skip the domain" do
        @obj.send(:can_order_certificates?)

        expect($redis.ttl(RedisKey.ssl_certificate_order_backoff("www.example.com"))).to be_within(5).of(@obj.send(:invalid_domain_cache_expires_in).to_i)
        expect(@custom_domain.certificate_orderable?).to eq false
      end

      it "keeps the back-off when Rails.cache is emptied by a deploy" do
        @obj.send(:can_order_certificates?)
        Rails.cache.clear

        expect(@custom_domain.certificate_orderable?).to eq false
      end
    end

    context "when DNS resolves again after a failed order" do
      before do
        @custom_domain.back_off_certificate_orders!(1.hour)
        allow_any_instance_of(CustomDomainVerificationService).to receive(:domains_resolving_to_gumroad).and_return(["www.example.com"])
      end

      it "orders and clears the stale back-off" do
        expect(@obj.send(:can_order_certificates?)).to eq true
        expect(@custom_domain.certificate_orderable?).to eq true
      end
    end
  end

  describe "#generate_certificate" do
    before do
      @letsencrypt_double = double("letsencrypt")
      allow(SslCertificates::LetsEncrypt).to receive(:new).with("test-domain").and_return(@letsencrypt_double)
    end

    it "invokes process method of LetsEncrypt service" do
      expect(@letsencrypt_double).to receive(:process)

      @obj.send(:generate_certificate, "test-domain")
    end
  end

  describe "#process" do
    context "when `can_order_certificates?` returns false" do
      before do
        allow_any_instance_of(described_class).to receive(:can_order_certificates?).and_return([false, "sample error message"])
      end

      it "logs a message" do
        expect(@obj).to receive(:log_message).with(@custom_domain.domain, "sample error message")

        @obj.process
      end
    end

    context "when the certificate is successfully created" do
      before do
        @resolving_domains = ["example.com", "www.example.com"]
        allow(@obj).to receive(:can_order_certificates?).and_return(true)
        allow_any_instance_of(CustomDomainVerificationService).to receive(:domains_resolving_to_gumroad).and_return(@resolving_domains)

        @resolving_domains.each do |domain|
          allow(@obj).to receive(:generate_certificate).with(domain).and_return(true)
        end
      end

      it "set ssl_certificate_issued_at and logs a message" do
        @resolving_domains.each do |domain|
          expect(@obj).to receive(:generate_certificate).with(domain)
          expect(@obj).to receive(:log_message).with(domain, "Issued SSL certificate.")
        end

        time = Time.current
        travel_to(time) do
          @obj.process
        end

        expect(@custom_domain.reload.ssl_certificate_issued_at.to_i).to eq time.to_i
        expect(@custom_domain).to be_routable
        expect(@custom_domain.routability_checked_at).to be_present
      end

      it "does not activate results generated for a domain that changed" do
        allow(@custom_domain)
          .to receive(:activate_with_routability!)
          .with(true, checked_domain: @custom_domain.domain, observed_at: kind_of(Time))
          .and_return(false)

        @resolving_domains.each do |domain|
          expect(@obj).not_to receive(:log_message).with(domain, "Issued SSL certificate.")
        end
        expect(@obj)
          .to receive(:log_message)
          .with(@custom_domain.domain, "Domain changed before SSL certificate activation.")

        @obj.process
      end
    end

    context "when a name started resolving after the row's certificate was issued" do
      before do
        @custom_domain.set_ssl_certificate_issued_at!
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .with("example.com").and_return(true)
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?)
          .with("www.example.com").and_return(false)

        ["example.com", "www.example.com"].each do |domain|
          allow(@obj).to receive(:generate_certificate).with(domain).and_return(true)
        end
      end

      it "orders a certificate despite the fresh row timestamp" do
        expect(@obj).to receive(:generate_certificate).with("www.example.com")

        @obj.process
      end
    end

    context "when only the configured hostname's counterpart receives a certificate" do
      before do
        allow(@obj).to receive(:can_order_certificates?).and_return(true)
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com"])
        allow(@obj).to receive(:generate_certificate).with("example.com").and_return(true)
      end

      it "caches the configured hostname as unroutable" do
        @obj.process

        expect(@custom_domain.reload).not_to be_routable
        expect(@custom_domain.routability_checked_at).to be_present
      end
    end

    context "when a name points to Gumroad but did not resolve to Gumroad yet" do
      before do
        allow(@obj).to receive(:can_order_certificates?).and_return(true)
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_pointed_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["www.example.com"])
        allow(@obj).to receive(:generate_certificate).with("www.example.com").and_return(true)
      end

      it "schedules another order to cover the name once it resolves" do
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?).with("example.com").and_return(false)

        @obj.process

        expect(@custom_domain.reload.ssl_certificate_issued_at).to be_present
        job = GenerateSslCertificate.jobs.last
        expect(job["args"]).to eq([@custom_domain.id])
        expect(job["at"]).to be_within(5).of(described_class::UNRESOLVED_NAME_RECHECK_DELAY.from_now.to_f)
      end

      it "schedules nothing when that name already has a certificate" do
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?).with("example.com").and_return(true)

        expect { @obj.process }.not_to change { GenerateSslCertificate.jobs.size }
      end

      it "on the follow-up, orders the name that now resolves" do
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?).with("example.com").and_return(false)
        @obj.process

        follow_up = described_class.new(@custom_domain.reload)
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:has_valid_ssl_certificate_for?).with("www.example.com").and_return(true)
        expect(follow_up).to receive(:generate_certificate).with("example.com").and_return(true)
        allow(follow_up).to receive(:generate_certificate).with("www.example.com").and_return(true)

        expect { follow_up.process }.not_to change { GenerateSslCertificate.jobs.size }
        expect(@custom_domain.reload).to be_routable
      end
    end

    context "when every name that points to Gumroad resolves to Gumroad" do
      before do
        allow(@obj).to receive(:can_order_certificates?).and_return(true)
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_pointed_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow_any_instance_of(CustomDomainVerificationService)
          .to receive(:domains_resolving_to_gumroad)
          .and_return(["example.com", "www.example.com"])
        allow(@obj).to receive(:generate_certificate).and_return(true)
      end

      it "schedules no follow-up order" do
        expect { @obj.process }.not_to change { GenerateSslCertificate.jobs.size }
      end
    end

    context "when the certificate generation fails" do
      before do
        allow_any_instance_of(described_class).to receive(:can_order_certificates?).and_return(true)
        allow_any_instance_of(described_class).to receive(:generate_certificate).and_return(false)
        allow_any_instance_of(CustomDomainVerificationService).to receive(:domains_resolving_to_gumroad).and_return([@custom_domain.domain])

        @custom_domain.set_ssl_certificate_issued_at!
      end

      it "backs off further orders and resets custom_domain's ssl_certificate_issued_at attribute" do
        expect(@obj).to receive(:log_message).with(@custom_domain.domain, "LetsEncrypt order failed. Next retry in about 8 hours.")

        @obj.process

        expect($redis.ttl(RedisKey.ssl_certificate_order_backoff(@custom_domain.domain))).to be_within(5).of(@obj.send(:invalid_domain_cache_expires_in).to_i)
        expect(@custom_domain.reload.ssl_certificate_issued_at).to be_nil
      end
    end

    # Regression for issue #6184: a lapsed apex can keep a CNAME record pointing
    # at CUSTOM_DOMAIN_CNAME while its A record now resolves to a registrar
    # parking page. Such a name passes the lenient CNAME check but fails ACME
    # validation every time, and repeated failures get Let's Encrypt to pause
    # the whole account for those hostnames — so ordering must skip any variant
    # that doesn't actually resolve to Gumroad.
    context "when a variant only carries a stale CNAME record and no longer resolves to Gumroad" do
      let(:custom_domain) { create(:custom_domain, domain: "cook-example.com") }
      let(:obj) { described_class.new(custom_domain) }

      let(:gumroad_ips) { ["100.0.0.1", "100.0.0.2", "100.0.0.3"] }
      let(:static_ips)  { ["100.0.0.10", "100.0.0.20"] }
      let(:parking_ips) { ["162.0.0.9"] }

      def stub_a_record(host, ips)
        allow_any_instance_of(Resolv::DNS)
          .to receive(:getresources)
          .with(host, Resolv::DNS::Resource::IN::A)
          .and_return(ips.map { |ip| double(address: ip) })
      end

      before do
        # Both apex and www advertise a CNAME record to CUSTOM_DOMAIN_CNAME, so
        # the lenient #domains_pointed_to_gumroad returns both.
        allow_any_instance_of(Resolv::DNS)
          .to receive(:getresources)
          .with(anything, Resolv::DNS::Resource::IN::CNAME)
          .and_return([double(name: CUSTOM_DOMAIN_CNAME)])

        stub_a_record(CUSTOM_DOMAIN_CNAME, gumroad_ips)
        stub_a_record(CUSTOM_DOMAIN_STATIC_IP_HOST, static_ips)
      end

      context "when only the www variant resolves to Gumroad" do
        before do
          stub_a_record("cook-example.com", parking_ips)     # lapsed apex -> parking page
          stub_a_record("www.cook-example.com", gumroad_ips) # www still points at us
        end

        it "orders a certificate only for the resolving variant" do
          expect(obj).to receive(:generate_certificate).with("www.cook-example.com").and_return(true)
          expect(obj).not_to receive(:generate_certificate).with("cook-example.com")

          obj.process

          expect(custom_domain.reload.ssl_certificate_issued_at).to be_present
        end
      end

      context "when neither variant resolves to Gumroad" do
        before do
          stub_a_record("cook-example.com", parking_ips)
          stub_a_record("www.cook-example.com", parking_ips)
        end

        it "orders no certificate and reports that no domains resolve to Gumroad" do
          expect(obj).not_to receive(:generate_certificate)
          expect(obj).to receive(:log_message).with("cook-example.com", "No domains resolve to Gumroad")

          obj.process
        end
      end
    end
  end
end
