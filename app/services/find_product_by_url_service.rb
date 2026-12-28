# frozen_string_literal: true

# Resolves a pasted product page URL to its product, the way the product page itself is routed:
# a seller's subdomain or custom domain, a product's own custom domain, or /l/ on the root domain.
class FindProductByUrlService
  PRODUCT_PATH = %r{\A/l/(?<permalink>[^/]+)}
  ROOT_HOSTS = [DOMAIN, ROOT_DOMAIN].map { _1.split(":").first.downcase }.uniq.freeze
  SHORT_HOST = SHORT_DOMAIN.split(":").first.downcase.freeze

  def initialize(url)
    @url = url.to_s.strip
  end

  def perform
    return if host.blank?

    permalink = CGI.unescape(uri.path[PRODUCT_PATH, :permalink].to_s)
    return Link.fetch(permalink) if ROOT_HOSTS.include?(host)
    return Link.fetch(CGI.unescape(uri.path.delete_prefix("/").split("/").first.to_s)) if host == SHORT_HOST

    if permalink.present?
      seller = User.find_by_hostname(host)
      Link.fetch_leniently(permalink, user: seller) if seller
    else
      CustomDomain.find_by_host(host)&.product
    end
  end

  private
    attr_reader :url

    def host
      uri&.host.to_s.downcase
    end

    def uri
      return @uri if defined?(@uri)

      @uri = begin
        parsed = URI.parse(url.match?(%r{\Ahttps?://}i) ? url : "https://#{url}")
        parsed if parsed.is_a?(URI::HTTP)
      rescue URI::InvalidURIError
        nil
      end
    end
end
