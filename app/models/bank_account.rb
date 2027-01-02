# frozen_string_literal: true

class BankAccount < ApplicationRecord
  include ExternalId
  include Deletable

  # Form examples Stripe refuses in live mode ("Known test bank accounts cannot be used in live mode.").
  # The check skips Stripe test mode, which accepts these codes and whose fixtures use them.
  EXAMPLE_BANK_CODES = {
    "TaiwanBankAccount" => "AAAATWTXXXX",
    "MoroccoBankAccount" => "AAAAMAMAXXX",
    "AntiguaAndBarbudaBankAccount" => "AAAAAGAGXYZ",
    "SaintLuciaBankAccount" => "AAAALCLCXYZ",
    "TanzaniaBankAccount" => "AAAATZTXXXX",
    "NamibiaBankAccount" => "AAAANANXXYZ",
    "RwandaBankAccount" => "AAAARWRWXXX",
    "EcuadorBankAccount" => "AAAAECE1XXX",
    "BotswanaBankAccount" => "AAAABWBWXXX",
    "OmanBankAccount" => "AAAAOMOMXXX",
    "MadagascarBankAccount" => "AAAAMGMGXXX",
    "MoldovaBankAccount" => "AAAAMDMDXXX",
    "PanamaBankAccount" => "AAAAPAPAXXX",
    "NigeriaBankAccount" => "AAAANGLAXXX",
    "ArmeniaBankAccount" => "AAAAAMNNXXX",
    "EthiopiaBankAccount" => "AAAAETETXXX",
    "BruneiBankAccount" => "AAAABNBBXXX",
    "NorthMacedoniaBankAccount" => "AAAAMK2XXXX",
    "BhutanBankAccount" => "AAAABTBTXXX",
    "LaosBankAccount" => "AAAALALAXXX",
    "MozambiqueBankAccount" => "AAAAMZMXXXX",
    "GabonBankAccount" => "AAAAGAGAXXX",
    "BahamasBankAccount" => "AAAABSNSXXX",
    "MongoliaBankAccount" => "AAAAMNUBXXX",
    "AlgeriaBankAccount" => "AAAADZDZXXX",
    "MacaoBankAccount" => "AAAAMOMXXXX",
    "ElSalvadorBankAccount" => "AAAASVS1XXX",
    "PakistanBankAccount" => "AAAAPKKAXXX",
    "GuatemalaBankAccount" => "AAAAGTGCXYZ",
    "MauritiusBankAccount" => "AAAAMUMUXYZ",
    "KazakhstanBankAccount" => "AAAAKZKZXXX",
    "AlbaniaBankAccount" => "AAAAALTXXXX",
    "BahrainBankAccount" => "AAAABHBMXYZ",
    "JordanBankAccount" => "AAAAJOJOXXX",
    "AngolaBankAccount" => "AAAAAOAOXXX",
    "KuwaitBankAccount" => "AAAAKWKWXYZ",
    "TurkeyBankAccount" => "AAAAPKKAXXX",
  }.freeze

  # Example account numbers the payout form shows, so many unrelated sellers type them. They never identify a
  # person. Keep in sync with COUNTRY_ACCOUNT_NUMBER_HINTS in payoutAccountNumbers.ts (checked by a spec).
  GENERIC_EXAMPLE_ACCOUNT_NUMBER = "1234567890"
  EXAMPLE_ACCOUNT_NUMBERS = {
    "MoroccoBankAccount" => "MA64011519000001205000534921",
    "SenegalBankAccount" => "SN08SN0100152000048500003035",
    "SerbiaBankAccount" => "RS35908000000001650142",
    "MoldovaBankAccount" => "MD24AG000225100013104168",
    "GambiaBankAccount" => "000123000456000789",
    "MozambiqueBankAccount" => "001234567890123456789",
    "QatarBankAccount" => "QA87CITI123456789012345678901",
    "NorthMacedoniaBankAccount" => "MK49250120000058907",
    "GabonBankAccount" => "00001234567890123456789",
    "AlgeriaBankAccount" => "00001234567890123456",
    "EthiopiaBankAccount" => "0000000012345",
    "BangladeshBankAccount" => "1234567890123",
    "ArmeniaBankAccount" => "00001234567890",
    "ArgentinaBankAccount" => "0110000600000000000000",
    "PeruBankAccount" => "12345678901234567890",
    "MexicoBankAccount" => "032180000118359719",
    "KoreaBankAccount" => "00012345678901",
    "NewZealandBankAccount" => "1234567890123456",
    "JapanBankAccount" => "1234567",
    "GibraltarBankAccount" => "01234567",
    "TanzaniaBankAccount" => "0123456789",
    "OmanBankAccount" => "123456789012",
    "CanadianBankAccount" => "12345678",
  }.freeze

  # Accounts that many sellers saved although they belong to someone else. These companies give every customer the
  # same number and tell them apart by the payment reference, which our payouts don't carry.
  THIRD_PARTY_ACCOUNT_NUMBERS = [
    "CH3704835284238523000", # Revolut, Swiss francs
    "HR5223400091511175097", # Aircash, Croatia
    "AZ71AIIB45010019442900005299", # Kapital Bank, card top-ups
  ].freeze

  # More of them, whose owners have not published the number. This file is public, so each one is written as
  # account_number_digest gives it in production.
  THIRD_PARTY_ACCOUNT_NUMBER_DIGESTS = [
    "f334477f254dc882ab64b027f7a9ee2ffd88bfe76df9864089ee52a58be15167", # EasyStaff, a payment service for freelancers
    "4b0da8c24bf86d078fecf89a3802b6160a1feaddce6f1e2dc500f8d2c989e18b", # one person's account at Wise
  ].freeze

  belongs_to :user, optional: true
  has_many :payments
  belongs_to :credit_card, optional: true

  encrypts :account_number

  alias_attribute :stripe_external_account_id, :stripe_bank_account_id

  validates_presence_of :user, :account_number, :account_number_last_four, :account_holder_full_name,
                        message: "We could not save your bank account information."

  validate :refuse_example_bank_code, unless: -> { Stripe.api_key.to_s.start_with?("sk_test_") }
  validate :refuse_example_account_number, unless: -> { Stripe.api_key.to_s.start_with?("sk_test_") }
  validate :refuse_third_party_account_number

  after_create_commit :handle_stripe_bank_account
  after_create_commit :handle_compliance_info_request
  after_create :update_user_products_search_index
  after_update_commit :enqueue_user_products_recommendability_refresh, if: :active_status_changed?

  # This state machine can be expanded once we implement a complex verification process.
  state_machine(:state, initial: :unverified) do
    event :mark_verified do
      transition unverified: :verified
    end
  end

  # Skips shared account numbers: sellers who typed the same one share a fingerprint, not a bank account.
  def self.identifying_stripe_fingerprints
    where.not(stripe_fingerprint: [nil, ""]).reject(&:shared_account_number?).map(&:stripe_fingerprint).uniq
  end

  # Filters the matching side too: a number can share its Stripe fingerprint with an example it is not equal to
  # (El Salvador pads both to the same IBAN).
  def self.user_ids_identified_by(fingerprints)
    where(stripe_fingerprint: fingerprints).reject(&:shared_account_number?).map(&:user_id).uniq
  end

  # True for a number that unrelated sellers type and that never identifies a person.
  def shared_account_number?
    example_account_number? || third_party_account_number?
  end

  # True for an account that is known to belong to someone else. Payouts sent to it don't reach the seller.
  # Countries can add their own.
  def third_party_account_number?
    number = compact_account_number
    THIRD_PARTY_ACCOUNT_NUMBERS.include?(number) ||
      THIRD_PARTY_ACCOUNT_NUMBER_DIGESTS.include?(account_number_digest(number))
  end

  # Reads the column, because CardBankAccount#account_number returns the card's masked number.
  def example_account_number?
    number = self[:account_number].to_s.strip.upcase
    number == GENERIC_EXAMPLE_ACCOUNT_NUMBER || number == EXAMPLE_ACCOUNT_NUMBERS[self.class.name]
  end

  # Public: The routing transit number that is the identifier used to reference
  # the final destination institution/location where the funds will be delivered.
  # In some countries this will be the bank number (e.g. US), in others it will be
  # a combination of bank number and the branch code, or other fields.
  def routing_number
    bank_number
  end

  def account_number_visual
    "******#{account_number_last_four}"
  end

  def formatted_account
    "#{bank_name || routing_number} - #{account_number_visual}"
  end

  def bank_name
    nil
  end

  def country
    Compliance::Countries::USA.alpha2
  end

  def currency
    Currency::USD
  end

  def stripe_external_account_country
    country
  end

  def stripe_external_account_currency
    currency
  end

  # Stripe resolves a BIC case-sensitively; digit-only codes are unaffected by upcase.
  def stripe_external_account_routing_number
    routing_number&.strip&.upcase
  end

  def to_hash
    hash = {
      bank_number:,
      routing_number:,
      account_number: account_number_visual,
      bank_account_type:
    }
    hash[:bank_name] = bank_name if bank_name.present?
    hash
  end

  def mark_deleted!(validate: true)
    self.deleted_at = Time.current
    save!(validate:)
  end

  # The routing fields with the labels the payout form puts next to them, so a rejection can quote
  # back the value that was refused instead of leaving the seller to guess which box was wrong.
  #
  # Ordered aliases before the raw columns they alias: a country that calls branch_code its
  # "transit number" must be described that way once, not twice under both names.
  ROUTING_FIELD_LABELS = {
    transit_number: "transit number",
    institution_number: "institution number",
    bsb_number: "BSB",
    sort_code: "sort code",
    ifsc: "IFSC",
    clearing_code: "clearing code",
    bank_code: "bank code",
    branch_code: "branch code",
  }.freeze
  private_constant :ROUTING_FIELD_LABELS

  # ["bank code JSCLUZ22XXX", "branch code 00401"], or the bare routing number for the countries
  # that collect a single unlabelled value. Empty when there is nothing to name.
  def routing_field_descriptions
    described_columns = []
    descriptions = ROUTING_FIELD_LABELS.filter_map do |attribute, label|
      next unless respond_to?(attribute)

      value = public_send(attribute)
      next if value.blank?

      column = self.class.attribute_aliases[attribute.to_s] || attribute.to_s
      next unless described_columns.exclude?(column)

      described_columns << column
      "#{label} #{value}"
    end
    return descriptions if descriptions.any?

    routing_number.present? ? ["routing number #{routing_number}"] : []
  end

  # "bank code JSCLUZ22XXX and branch code 00401". Blank when nothing can be named, so callers can
  # append it to a rejection message without checking first.
  def routing_fields_sentence
    routing_field_descriptions.to_sentence
  end

  # True when the seller filled in a first-half code AND a separate branch code, which is the shape
  # that makes "we couldn't find the bank" ambiguous: two boxes, and a rejection naming neither. Hong
  # Kong calls its first half a clearing code rather than a bank code, and has the same ambiguity.
  def has_separate_branch_code?
    return false if branch_code.blank?

    %i[bank_code clearing_code].any? { |attribute| respond_to?(attribute) && public_send(attribute).present? }
  end

  # Stripe reports a ba_ id we still hold as gone either way: deleted, or replaced (usually by a
  # Financial Connections session). Both mean only the seller can re-add the account.
  STALE_EXTERNAL_ACCOUNT_MESSAGES = [
    /has been deleted and can no longer be used/,
    /No such external account/,
  ].freeze

  def self.stale_external_account_message?(message)
    STALE_EXTERNAL_ACCOUNT_MESSAGES.any? { |pattern| pattern.match?(message.to_s) }
  end

  def supports_instant_payouts?
    return false unless stripe_connect_account_id.present? && stripe_external_account_id.present?

    @supports_instant_payouts ||= begin
      external_account = Stripe::Account.retrieve_external_account(
        stripe_connect_account_id,
        stripe_external_account_id
      )

      external_account.available_payout_methods.include?("instant")
    rescue Stripe::StripeError => e
      ErrorNotifier.notify(e) unless BankAccount.stale_external_account_message?(e.message)
      false
    end
  end

  private
    def refuse_example_bank_code
      example = EXAMPLE_BANK_CODES[self.class.name]
      return if example.nil? || bank_number.to_s.strip.upcase != example
      return unless new_record? || will_save_change_to_bank_number?

      errors.add :base, "That is the form's example, not a real code. Enter your own bank's SWIFT / BIC code."
    end

    def refuse_example_account_number
      return unless new_record? || will_save_change_to_account_number?
      return unless example_account_number?

      errors.add :base, "That is the form's example, not a real account number. Enter your own account number."
    end

    def refuse_third_party_account_number
      return unless new_record? || will_save_change_to_account_number?
      return unless third_party_account_number?

      errors.add :base, "That IBAN belongs to someone else, such as a bank or company. Enter the IBAN of a bank account in your name."
    end

    # Older payout settings kept spaces between IBAN groups, but Stripe received the number without them. Compares
    # bytes, because a decrypted number is binary and a Unicode pattern raises on the few that are not plain ASCII.
    def compact_account_number
      self[:account_number].to_s.b.gsub(/[^A-Za-z0-9]/, "").upcase
    end

    # One way, so that nobody can turn a published digest back into the number. This key never changes, because
    # external ids depend on it.
    def account_number_digest(number)
      OpenSSL::HMAC.hexdigest("SHA256", ObfuscateIds::CIPHER_KEY, "account-number:#{number}")
    end

    def handle_stripe_bank_account
      HandleNewBankAccountWorker.perform_in(5.seconds, id)
    end

    def handle_compliance_info_request
      UserComplianceInfoRequest.handle_new_bank_account(self)
    end

    def account_number_decrypted
      account_number
    end

    def update_user_products_search_index
      return if user.bank_accounts.alive.count > 1
      user.products.find_each do |product|
        product.enqueue_index_update_for(["is_recommendable"])
      end
    end

    def active_status_changed?
      saved_change_to_deleted_at? && saved_change_to_deleted_at.any?(&:nil?)
    end

    def enqueue_user_products_recommendability_refresh
      return if user_has_another_payout_method?

      RefreshUserProductsRecommendationEligibilityJob.perform_async(user_id)
    rescue => enqueue_error
      # Do not run the catalog refresh inline: Stripe payout recovery calls
      # mark_deleted! before reverse_internal_transfer_or_hold_payouts!, and a
      # large-catalog sync pass would delay money reverse/hold when Redis is down.
      report_recommendability_refresh_error(enqueue_error, "enqueue")
    end

    def user_has_another_payout_method?
      user.payment_address.present? ||
        user.bank_accounts.alive.where.not(id:).exists? ||
        user.stripe_connect_account.present? ||
        user.has_paypal_account_connected?
    end

    def report_recommendability_refresh_error(error, action)
      Rails.logger.error("Failed to #{action} product recommendation refresh for bank account #{id}: #{error.class}: #{error.message}")
      ErrorNotifier.notify(error, bank_account_id: id, user_id:)
    rescue
      nil
    end
end
