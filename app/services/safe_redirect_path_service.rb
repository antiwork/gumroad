# frozen_string_literal: true

class SafeRedirectPathService
  def initialize(path, request, allow_subdomain_host: true)
    @path = normalize_path_separators(path)
    @allow_subdomain_host = allow_subdomain_host
    @request = request
  end

  def process
    return "/" if path.blank?

    if web_url?(url) && web_url?(raw_url)
      path
    else
      relative_path
    end
  end

  private
    attr_reader :path, :request, :allow_subdomain_host

    def normalize_path_separators(path)
      return path if path.nil?
      authority_and_path, separator, query_and_fragment = path.partition(/[?#]/)
      normalized_authority_and_path = authority_and_path.tr("\\", "/").gsub(/%5[Cc]/, "/")
      "#{normalized_authority_and_path}#{separator}#{query_and_fragment}"
    end

    def relative_path
      _path = url.path.to_s.gsub(/^\/+/, "/")
      # A host-relative path must start with "/" — otherwise Rails' redirect_to
      # concatenates it directly onto the request host (e.g. "dashboard" becomes
      # "https://gumroad.comdashboard"), which raises UnsafeRedirectError. Paths
      # that are only a query string (e.g. "?query=param") are left as-is.
      _path = "/#{_path}" unless _path.empty? || _path.start_with?("/")
      [_path, url.query].compact.join("?").presence || "/"
    end

    def web_url?(candidate)
      [nil, "http", "https"].include?(candidate.scheme&.downcase) && allowed_host?(candidate.host)
    end

    def allowed_host?(host)
      host == request.host || (allow_subdomain_host && subdomain_host?(host))
    end

    def subdomain_host?(host)
      host =~ /.*\.#{Regexp.escape(domain)}\z/
    end

    def url
      @_url ||= parse_url(CGI.unescape(path))
    end

    # `process` returns the path without decoding it, so its host must be checked undecoded too:
    # "//gumroad.com%2F@evil.com" decodes to host gumroad.com, but browsers go to evil.com.
    def raw_url
      @_raw_url ||= parse_url(path)
    end

    def parse_url(value)
      URI.parse(Addressable::URI.escape(value.split("#").first))
    rescue Addressable::URI::InvalidURIError, URI::InvalidURIError
      # A scheme with no authority ("https://") is not a usable redirect target;
      # fall back to the site root rather than 500 the request.
      Addressable::URI.parse("/")
    end

    def domain
      ROOT_DOMAIN
    end
end
