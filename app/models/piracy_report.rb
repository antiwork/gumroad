# frozen_string_literal: true

class PiracyReport < ApplicationRecord
  MONTHLY_LIMIT = 5
  MIN_SUCCESSFUL_SALES = 1
  MAX_REASON_LENGTH = 280
  # The reported URL prints in the notice as written, so it gets a tighter bound than the column.
  MAX_REPORTED_URL_LENGTH = 500
  MAX_SIGNED_BY_NAME_LENGTH = 255
  # The seller checks every one of these to sign, and the report records which version they saw.
  # Changing any text means a new version.
  SIGNATURE_STATEMENT_VERSION = "2026-10-07"
  SIGNATURE_CONFIRMATIONS = {
    "details_shared" => "The notice shows my legal name and email address. The site can share the notice with the person who posted the page, and the notice may be published, for example on Lumen.",
    "own_statements" => "I have read this notice, and I make its statements myself, including the statement under penalty of perjury.",
    "misrepresentation_liability" => "If I knowingly misrepresent that this page infringes my work, I can be liable for damages, costs and attorneys' fees under 17 U.S.C. § 512(f).",
    "fair_use_considered" => "I considered whether the page could be a licensed use or a fair use of my work, such as a review, a commentary or a short excerpt.",
    "authorize_gumroad" => "I authorize Gumroad to send this notice by email for me, and to put my typed name on it as my signature.",
  }.freeze
  EXTERNAL_ID_LENGTH = 21
  EXTERNAL_ID_ALPHABET = "_-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

  HOSTED_ON_GUMROAD_ERROR = "Pages hosted on Gumroad are reported through the terms of service process"
  SOURCES = %w[dashboard support].freeze
  REPLY_TOKEN_LENGTH = 16
  OUTCOMES = %w[removed no_response restored withdrawn].freeze
  # 17 U.S.C. 512(g)(2)(C): the host restores the page 10 to 14 business days after a counter-notice.
  RESTORATION_BUSINESS_DAYS = (10..14)
  MAX_COUNTER_NOTICE_LENGTH = 20_000
  # A MySQL TEXT column holds 65,535 bytes, and a counter-notice can be multibyte.
  MAX_COUNTER_NOTICE_BYTES = 65_535
  # A host can remove the page and get a counter-notice later, so these outcomes can still change.
  REOPENABLE_OUTCOMES = %w[removed no_response].freeze
  # A sent notice with no delivered or bounced event after this long was probably dropped silently.
  DELIVERY_CONFIRMATION_WINDOW = 24.hours
  SCREENING_VERDICTS = %w[pass fail review].freeze
  # Judgment checks only the agent can make. What Rails can prove is in PiracyReports::Eligibility.
  SCREENING_CHECKS = %w[
    page_offers_work
    not_other_authorized_use
    not_licensee_or_related_party
  ].freeze
  # Every state before the notice leaves. Closing the account cancels a report in one of these.
  CANCELLABLE_STATES = %w[requested screening awaiting_signature signed].freeze

  belongs_to :seller, class_name: "User"
  belongs_to :product, class_name: "Link"
  before_validation :generate_external_id, on: :create
  before_validation :set_normalized_url_digest

  validates :external_id, :state, :url, :normalized_url_digest, presence: true
  validates :url, length: { maximum: MAX_REPORTED_URL_LENGTH }
  validates :ticket_url, length: { maximum: 1024 }
  validates :recipient_email, length: { maximum: 254 }
  validates :source, inclusion: { in: SOURCES }
  validate :url_is_http_url

  state_machine :state, initial: :requested do
    event :start_screening do
      transition requested: :screening
    end

    event :pass_screening do
      transition screening: :awaiting_signature
    end

    event :fail_screening do
      transition screening: :declined
    end

    event :sign do
      transition awaiting_signature: :signed
    end

    event :send_notice do
      transition signed: :sent
    end

    event :receive_counter_notice do
      transition %i[sent resolved] => :counter_noticed
    end

    event :resolve do
      transition %i[sent counter_noticed resolved] => :resolved
    end

    event :cancel do
      transition CANCELLABLE_STATES.map(&:to_sym) => :cancelled
    end
  end

  # Two kinds of report stay in `screening` after the agent has answered, and both wait on a person:
  # a pass on a host the registry cannot route, and a `review` verdict the agent could not decide.
  # The verdict tells them apart from each other and from a report the agent has not looked at yet.
  scope :blocked_on_recipient, -> { where(state: "screening", screening_verdict: "pass") }
  scope :needs_review, -> { where(state: "screening", screening_verdict: "review") }
  # A later delivered event wins: a timeout can record a failure for a notice the provider still delivered.
  scope :delivery_failed, -> { where(state: "sent", delivered_at: nil).where.not(delivery_failed_at: nil) }
  scope :delivery_unconfirmed, lambda {
    where(state: "sent", delivered_at: nil, delivery_failed_at: nil).where(sent_at: ...DELIVERY_CONFIRMATION_WINDOW.ago)
  }
  scope :cancellable, -> { where(state: CANCELLABLE_STATES) }

  def blocked_on_recipient?
    screening? && screening_verdict == "pass"
  end

  def needs_review?
    screening? && screening_verdict == "review"
  end

  # The seller signs the text frozen on the row, so the signature and the digest travel together.
  # The lock makes the transition and the signature one step against a second submit.
  def record_signature!(name, confirmations:, statement_version:, ip:)
    with_lock do
      errors.add(:base, "This report is not ready to sign") unless awaiting_signature?
      errors.add(:base, "The notice has not been generated yet") if notice_text.blank?
      errors.add(:base, "Check every confirmation to sign") unless (SIGNATURE_CONFIRMATIONS.keys - Array(confirmations).map(&:to_s)).empty?
      # A page left open across a wording change must not record agreement to text the seller never saw.
      errors.add(:base, "The confirmations changed. Reload the page and read them again.") unless statement_version.to_s == SIGNATURE_STATEMENT_VERSION
      # Invisible format characters (zero-width, bidi overrides) could blank or disguise the signature.
      signed_by_name = name.to_s.gsub(/\p{Cf}/, "").squish
      errors.add(:signed_by_name, "must be your full legal name") if signed_by_name.blank?
      errors.add(:signed_by_name, "is too long") if signed_by_name.length > MAX_SIGNED_BY_NAME_LENGTH
      next false if errors.any?

      signed_at = Time.current
      # § 512(c)(3)(A)(i) needs the signature in the notice itself, so it becomes part of the sent text.
      signed_text = "#{notice_text.rstrip}\n\nSigned: /s/ #{signed_by_name}, #{signed_at.strftime("%B %-d, %Y")}\n"
      assign_attributes(
        signed_by_name:, signed_at:, signed_ip: ip, signature_statement_version: SIGNATURE_STATEMENT_VERSION,
        notice_text: signed_text, notice_digest: Digest::SHA256.hexdigest(signed_text)
      )
      sign
    end
  end

  def self.parse_http_url(value)
    uri = URI.parse(value.to_s.strip)
    # Credentials before the host let a URL print another domain first ("https://other.com@host/").
    uri if uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.blank?
  rescue URI::InvalidURIError
    nil
  end

  def self.normalized_host(host)
    host.to_s.downcase.chomp(".").delete_prefix("www.")
  end

  # Two spellings of the same page must collide on the unique index, so drop the scheme, "www.",
  # the fragment, a trailing slash and query order. A non-default port stays: it can be another server.
  def self.normalize_url(value)
    uri = parse_http_url(value)
    return if uri.nil?

    path = uri.path.presence || "/"
    path = path.chomp("/") if path.length > 1
    query = uri.query.to_s.split("&").sort.join("&").presence
    port = ":#{uri.port}" unless uri.port == uri.default_port
    "#{normalized_host(uri.host)}#{port}#{path}#{"?#{query}" if query}"
  end

  def self.gumroad_domains
    [ROOT_DOMAIN, SHORT_DOMAIN, DISCOVER_DOMAIN, API_DOMAIN, DEFAULT_EMAIL_DOMAIN].compact.map { _1.to_s.split(":").first.downcase }.uniq
  end

  def self.gumroad_host?(host)
    host = normalized_host(host)
    gumroad_domains.any? { |domain| host == domain || host.end_with?(".#{domain}") }
  end

  # A seller's custom domain is hosted by Gumroad too, so it goes through the terms of service.
  # Anyone can type any domain into the custom-domain field, so a row alone proves nothing:
  # only a domain that passed DNS verification, or that Gumroad issued a certificate for,
  # has ever pointed at Gumroad.
  def self.gumroad_hosted?(host)
    normalized = normalized_host(host)
    return true if gumroad_host?(normalized)

    CustomDomain.alive
      .where(domain: [normalized, "www.#{normalized}"])
      .merge(CustomDomain.verified.or(CustomDomain.where.not(ssl_certificate_issued_at: nil)))
      .exists?
  end

  def self.created_this_month_count(seller)
    where(seller_id: seller.id, created_at: Time.current.beginning_of_month..).count
  end

  # Sellers who lost the piracy_reports flag still need a way back to the reports they filed.
  def self.filed_by?(seller)
    where(seller_id: seller.id).exists?
  end

  # Replies to the notice reach support@ tagged with the report, so gumclaw can match them.
  def reply_to_address
    "support+piracy-#{reply_token}@#{DEFAULT_EMAIL_DOMAIN}"
  end

  # Weekdays only: the app has no holiday calendar, so sellers see these dates as approximate.
  def restoration_window
    return if counter_notice_received_on.blank?

    [RESTORATION_BUSINESS_DAYS.first, RESTORATION_BUSINESS_DAYS.last].map { add_business_days(counter_notice_received_on, _1) }
  end

  def url_host
    self.class.normalized_host(self.class.parse_http_url(url)&.host)
  end

  private
    def add_business_days(date, days)
      days.times.reduce(date) do |day, _|
        day += 1
        day += 1 while day.saturday? || day.sunday?
        day
      end
    end

    def generate_external_id
      return if external_id.present?

      loop do
        self.external_id = Array.new(EXTERNAL_ID_LENGTH) { EXTERNAL_ID_ALPHABET[SecureRandom.random_number(EXTERNAL_ID_ALPHABET.length)] }.join
        break unless self.class.exists?(external_id:)
      end
    end

    def set_normalized_url_digest
      normalized = self.class.normalize_url(url)
      self.normalized_url_digest = Digest::SHA256.hexdigest(normalized) if normalized
    end

    def url_is_http_url
      if self.class.parse_http_url(url).nil?
        errors.add(:url, "must be an http or https URL")
      elsif embeds_another_url?
        errors.add(:url, "must not contain another URL")
      end
    end

    # A second URL inside the path or query would print in the notice as a second target.
    def embeds_another_url?
      url.strip.sub(%r{\Ahttps?://[^/?#]*}i, "").match?(/https?(:|%3a)/i)
    end
end
