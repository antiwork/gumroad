# frozen_string_literal: true

# The websites a seller allows to show their checkout in a frame, stored as origins such as
# `https://example.com` and sent to the browser as CSP `frame-ancestors`.
module EmbeddedCheckoutSites
  MAX_SITES = 50
  # Origins reach a response header, so nothing outside this shape is stored.
  HOST = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9-]{2,63}\z/

  class << self
    # Returns the origins and the entries that name no website.
    def parse(text)
      entries = text.to_s.split(/[\s,]+/).compact_blank
      origins = entries.index_with { origin(_1) }
      [origins.values.compact.uniq, origins.select { |_, origin| origin.nil? }.keys]
    end

    # A link can hold products of several sellers: only a site that all of them list may show it.
    def frame_ancestors(sellers)
      sources = sellers.map { |seller| seller.embedded_checkout_sites.flat_map { with_www(_1) } }.reduce(:&)
      ["'self'", *sources]
    end

    private
      def origin(entry)
        uri = Addressable::URI.parse(entry.include?("://") ? entry : "https://#{entry}").normalize
        host = uri.host.to_s
        port = ":#{uri.port}" if uri.port
        return "#{uri.scheme}://localhost#{port}" if host == "localhost" && uri.scheme.in?(%w[http https])
        return unless uri.scheme == "https" && website?(host.delete_prefix("*."))

        "https://#{host}#{port}"
      rescue Addressable::URI::InvalidURIError
        nil
      end

      # Refuses a name that many owners share, such as `co.uk` or `github.io`: with a wildcard it
      # would let strangers in.
      def website?(host)
        host.match?(HOST) && !host.match?(/\.\d+\z/) && PublicSuffix.valid?(host)
      end

      # Sellers name `example.com` when their site answers on `www.example.com`, and the reverse.
      def with_www(origin)
        host = origin.delete_prefix("https://")
        return [origin] if host == origin || host.start_with?("*.")
        return [origin, "https://#{host.delete_prefix("www.")}"] if host.start_with?("www.")

        PublicSuffix.domain(host[/\A[^:]+/]) == host[/\A[^:]+/] ? [origin, "https://www.#{host}"] : [origin]
      end
  end
end
