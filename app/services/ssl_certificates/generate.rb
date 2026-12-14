# frozen_string_literal: true

module SslCertificates
  class Generate < Base
    attr_reader :custom_domain

    include ActionView::Helpers::DateHelper

    # How long to wait before looking again at a name that points to Gumroad
    # but did not resolve to Gumroad yet when the order ran.
    UNRESOLVED_NAME_RECHECK_DELAY = 10.minutes

    def initialize(custom_domain)
      super()

      @custom_domain = custom_domain
      @domain_verification_service = CustomDomainVerificationService.new(domain: custom_domain.domain)
      @routability_observed_at = Time.current
    end

    def process
      can_order_certificates, error_message = can_order_certificates?

      if can_order_certificates
        order_certificates
      else
        log_message(custom_domain.domain, error_message)
      end
    end

    private
      attr_reader :domain_verification_service, :routability_observed_at

      def order_certificates
        # Only order for names whose DNS actually resolves to Gumroad. A name
        # that merely carries a stale CNAME record but resolves elsewhere would
        # fail ACME validation every time, and repeated failures get Let's
        # Encrypt to pause the whole account (issue #6184).
        resolving_domains = domain_verification_service.domains_resolving_to_gumroad

        all_certificates_generated = true
        resolving_domains.each do |domain|
          # `&=` will set all_certificates_generated to false if generate_certificate()
          # returns false for any of the domains.
          all_certificates_generated &= generate_certificate(domain)
        end

        if all_certificates_generated
          activated = custom_domain.activate_with_routability!(
            resolving_domains.include?(custom_domain.domain),
            checked_domain: custom_domain.domain,
            observed_at: routability_observed_at
          )
          if activated
            resolving_domains.each { |domain| log_message(domain, "Issued SSL certificate.") }
            recheck_names_still_propagating(resolving_domains)
          else
            log_message(custom_domain.domain, "Domain changed before SSL certificate activation.")
          end
        else
          # Reset ssl_certificate_issued_at
          custom_domain.reset_ssl_certificate_issued_at!

          custom_domain.back_off_certificate_orders!(invalid_domain_cache_expires_in)
          log_message(custom_domain.domain, "LetsEncrypt order failed. Next retry in #{time_ago_in_words(invalid_domain_cache_expires_in.from_now)}.")
        end
      end

      # Right after a seller changes DNS, a name can already point to Gumroad
      # (its CNAME or ALIAS record is in place) while its A records still give
      # the old addresses, so this order skipped it. The row is now stamped as
      # having a certificate, which hides it from the hourly renewal for weeks,
      # and that name would serve the default certificate until the daily
      # sweep. Look again shortly: the follow-up orders only if the name then
      # resolves to Gumroad and still has no certificate.
      def recheck_names_still_propagating(resolving_domains)
        pending_domains = domain_verification_service.domains_pointed_to_gumroad - resolving_domains
        return if pending_domains.empty?
        return if pending_domains.all? { |domain| resolving_domain_has_valid_certificate?(domain) }

        custom_domain.generate_ssl_certificate(delay: UNRESOLVED_NAME_RECHECK_DELAY, dedupe: true)
        pending_domains.each { |domain| log_message(domain, "Not resolving to Gumroad yet. Checking again in #{time_ago_in_words(UNRESOLVED_NAME_RECHECK_DELAY.from_now)}.") }
      rescue => e
        Rails.logger.info("Recheck of unresolved names failed for custom domain '#{custom_domain.domain}'. Error: #{e.inspect}")
      end

      def generate_certificate(domain)
        certificate_authority.new(domain).process
      end

      def hourly_rate_limit_reached?
        # Check if we have hit the rate limit.
        # We don't have to add `.alive` scope here because we should count the deleted domain
        # if a certificate was issued for it.
        CustomDomain.certificates_younger_than(rate_limit_hours).count > rate_limit
      end

      def can_order_certificates?
        return false, "Has valid certificate" if certificate_covers_every_resolving_domain?
        return false, "Hourly limit reached" if hourly_rate_limit_reached?
        return false, "Invalid domain" unless custom_domain.valid?

        if domain_verification_service.domains_resolving_to_gumroad.any?
          custom_domain.clear_certificate_order_backoff!
          true
        else
          # Read by CustomDomain#certificate_orderable? so the hourly renewal
          # fanout skips the domain; explicit orders still reach the live DNS
          # check above, which clears the entry once DNS resolves to us again.
          custom_domain.back_off_certificate_orders!(invalid_domain_cache_expires_in)
          [false, "No domains resolve to Gumroad"]
        end
      end

      # The row timestamp is stamped by whichever order last succeeded, so it says
      # nothing about a name that started resolving afterwards. An unreadable name
      # counts as covered for itself; a definite miss on another name still orders.
      def certificate_covers_every_resolving_domain?
        return false unless custom_domain.has_valid_certificate?(renew_in)

        domain_verification_service.domains_resolving_to_gumroad.all? do |domain|
          resolving_domain_has_valid_certificate?(domain)
        end
      rescue => e
        # The names could not even be enumerated (DNS or parse failure), so there
        # is nothing to order for; keep the no-op.
        Rails.logger.info("SSL certificate state check failed for custom domain '#{custom_domain.domain}'. Error: #{e.inspect}")
        true
      end

      def resolving_domain_has_valid_certificate?(domain)
        domain_verification_service.has_valid_ssl_certificate_for?(domain)
      rescue => e
        Rails.logger.info("SSL certificate state check failed for '#{domain}'. Error: #{e.inspect}")
        true
      end
  end
end
