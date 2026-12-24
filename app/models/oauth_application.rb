# frozen_string_literal: true

class OauthApplication < Doorkeeper::Application
  include ExternalId
  include Deletable
  include CdnUrlHelper

  has_many :resource_subscriptions, dependent: :destroy
  has_many :affiliate_credits
  has_many :links, foreign_key: :affiliate_application_id
  has_many :device_authorizations, class_name: "OauthDeviceAuthorization", foreign_key: :oauth_application_id, dependent: :destroy
  has_many :partner_sellers

  belongs_to :owner, class_name: "User", optional: true

  before_validation :set_default_scopes, on: :create

  validates :scopes, presence: true
  validate :affiliate_basis_points_must_fall_in_an_acceptable_range
  validate :validate_file

  ALLOW_CONTENT_TYPES = /jpeg|png|jpg/i
  MOBILE_API_OAUTH_APPLICATION_UID = GlobalConfig.get("MOBILE_API_OAUTH_APPLICATION_UID")
  # Client id compiled into the pre-Expo Android and iOS apps; installs of those builds still hold its tokens.
  LEGACY_MOBILE_API_OAUTH_APPLICATION_UID = "46410c2fb9aa741c1f03cdea099929c795d20de0282b352eac881dfa46b2b89c"

  scope :first_party_mobile, -> { where(uid: [MOBILE_API_OAUTH_APPLICATION_UID, LEGACY_MOBILE_API_OAUTH_APPLICATION_UID].compact) }

  # The retired in-product Store Agent registered one first-party app per seller under this name.
  # Those rows still exist (flagged is_first_party_agent_app), so the name stays reserved and the
  # ping-notification exclusion that keys on the flag stays. Identity comes from the flag; the name
  # carries no authorization meaning.
  FIRST_PARTY_AGENT_APP_NAME = "Gumroad Store Agent (internal)"
  FIRST_PARTY_AGENT_APP_REDIRECT_URI = "urn:ietf:wg:oauth:2.0:oob"
  FIRST_PARTY_AGENT_APP_SCOPES = Ai::StoreAgentScopes.all_scopes_string

  def validate_file
    return unless file.attached?

    if !file.image? || !file.content_type.match?(ALLOW_CONTENT_TYPES)
      errors.add(:base, "Invalid image type for icon, please try again.")
    end
  end

  LOCK_WAIT_SECONDS = 5
  LOCK_ATTEMPTS = 3
  LOCK_RETRY_BASE_DELAY_SECONDS = 0.25
  LOCK_RETRY_JITTER_SECONDS = 0.25

  # Raised once the bounded wait is spent, whether the row or a credential row inside the block
  # was contended. Callers that can answer with a retry rescue this, not every LockWaitTimeout.
  class LockUnavailable < ActiveRecord::LockWaitTimeout; end

  # Bounds each wait on the application row and retries, so a contended row costs seconds
  # instead of InnoDB's 50s. Retries only when this call owns the transaction: a
  # LockWaitTimeout aborts it, so an enclosing caller's transaction cannot be resumed.
  #
  # Whole-application sweeps (scope migrations, mark_deleted!, the device flow) take the row
  # exclusively. Issuing or revoking one user's credentials only has to wait for those, so it
  # takes the row `shared:` and never queues behind another shared holder.
  def with_application_lock(shared: false, &block)
    attempts = 0
    begin
      attempts += 1
      owns_transaction = !self.class.connection.current_transaction.joinable?
      with_bounded_lock_wait { with_lock(shared ? "LOCK IN SHARE MODE" : true, &block) }
    rescue ActiveRecord::LockWaitTimeout => e
      raise LockUnavailable, e.message unless owns_transaction && attempts < LOCK_ATTEMPTS

      sleep(attempts * LOCK_RETRY_BASE_DELAY_SECONDS + rand * LOCK_RETRY_JITTER_SECONDS)
      retry
    end
  end

  def mark_deleted!
    deleted_at = Time.current

    with_application_lock do
      access_grants.where(revoked_at: nil).update_all(revoked_at: deleted_at)
      access_tokens.where(revoked_at: nil).update_all(revoked_at: deleted_at)
      device_authorizations
        .where(status: [OauthDeviceAuthorization::STATUS_PENDING, OauthDeviceAuthorization::STATUS_APPROVED])
        .update_all(status: OauthDeviceAuthorization::STATUS_DENIED, denied_at: deleted_at, updated_at: deleted_at)
      resource_subscriptions.alive.update_all(deleted_at:)
      McpEventSubscription.where(oauth_application_id: id).delete_all
      update!(deleted_at:)
    end
  end

  def affiliate_basis_points_must_fall_in_an_acceptable_range
    return if affiliate_basis_points.nil?
    return if affiliate_basis_points >= 0 && affiliate_basis_points <= 7000

    errors.add(:base, "Affiliate commission must be between 0% and 70%")
  end

  has_one_attached :file

  def affiliate_basis_points=(affiliate_basis_points)
    return unless self.affiliate_basis_points.nil?

    self[:affiliate_basis_points] = affiliate_basis_points
  end

  def affiliate_percent
    return nil if affiliate_basis_points.nil?

    affiliate_basis_points / 100.0
  end

  # What a read-only access token may do. view_sales also lets it manage its own webhooks, which
  # deliver sales it can already read. Tax forms need full access.
  READ_ONLY_ACCESS_TOKEN_SCOPES = %w[view_public view_profile view_sales view_payouts].freeze

  # Returns an existing active access token with the same rights or creates one if none exist
  def get_or_generate_access_token(read_only: false)
    with_application_lock do
      allowed_scopes = read_only ? read_only_access_token_scopes : scopes.to_s
      ensure_access_grant_exists(allowed_scopes:)
      access_tokens.where(resource_owner_id: owner.id,
                          revoked_at: nil,
                          scopes: allowed_scopes).first_or_create!
    end
  end

  def revoke_access_for(user)
    revoked_at = Time.current

    with_application_lock(shared: true) do
      # Coordinate with device token polling on this application row before revoking tokens.
      # Pending codes have no owner yet; approve! rejects codes created before this revocation.
      deny_approved_device_authorizations_for(user, denied_at: revoked_at)
      Doorkeeper::AccessToken.revoke_all_for(id, user)
      resource_subscriptions.where(user:).alive.update_all(deleted_at: revoked_at)
      McpEventSubscription.where(user_id: user.id, oauth_application_id: id).delete_all
      # A seller who only linked through this partner leaves its listings. A seller who migrated keeps
      # the link, which the revenue share reads.
      partner_sellers.where(user:).alive.update_all(deleted_at: revoked_at) unless PartnerMigration.exists?(oauth_application_id: id, user_id: user.id)
    end
  end

  def revoke_access_tokens_for(user)
    revoked_at = Time.current

    with_application_lock(shared: true) do
      deny_approved_device_authorizations_for(user, denied_at: revoked_at)
      Doorkeeper::AccessToken.revoke_all_for(id, user)
    end
  end

  def icon_url
    return unless file.attached?

    cdn_url_for(file.url)
  end

  private
    def with_bounded_lock_wait
      connection = self.class.connection
      previous = connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{LOCK_WAIT_SECONDS}")
      yield
    ensure
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{previous.to_i}") if previous.present?
    end

    def deny_approved_device_authorizations_for(user, denied_at:)
      device_authorizations
        .where(
          resource_owner_id: user.id,
          status: OauthDeviceAuthorization::STATUS_APPROVED
        )
        .update_all(status: OauthDeviceAuthorization::STATUS_DENIED, denied_at:, updated_at: denied_at)
    end

    # view_public is Doorkeeper's default scope, so an application whose own scopes hold nothing readable
    # still gets a usable token.
    def read_only_access_token_scopes
      (READ_ONLY_ACCESS_TOKEN_SCOPES & ["view_public", *scopes.to_a]).join(" ")
    end

    def ensure_access_grant_exists(allowed_scopes:)
      access_grants.where(resource_owner_id: owner.id,
                          scopes: allowed_scopes,
                          redirect_uri:).first_or_create! { |access_grant| access_grant.expires_in = 60.years }
    end

    def set_default_scopes
      self.scopes = Doorkeeper.configuration.public_scopes.join(" ") unless self.scopes.present?
    end
end
