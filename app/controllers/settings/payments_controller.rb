# frozen_string_literal: true

class Settings::PaymentsController < Settings::BaseController
  include ActionView::Helpers::SanitizeHelper
  include AuditsPayoutSettingsChanges

  FRENCH_OVERSEAS_DEPARTMENT_MESSAGE = "French overseas departments are not valid compliance countries. Select France instead."
  FRENCH_OVERSEAS_DEPARTMENT_SWITCH_MESSAGE = "Your personal address is in a French overseas department, which can't be the country of an individual account. Switch back to Business, set the Country of your personal address to France and save, then switch to Individual."

  MILITARY_ZIP_MESSAGE = "We can't accept military (APO/FPO/DPO) ZIP codes for payouts. Please enter a physical US street address and its ZIP code."

  PAYOUT_SETUP_ALREADY_UNDERWAY_MESSAGE = "We're already setting up payouts for your account. Refresh this page in a moment to see its status."

  LIVE_BUSINESS_TYPE_RECONCILE_THROTTLE = 1.hour

  before_action :authorize

  def show
    enqueue_live_business_type_reconcile
    props = settings_presenter.payments_props(remote_ip: request.remote_ip)
    props[:country_change_warning] = flash[:country_change_warning]
    SocialConnectFunnel.record_offers!(
      user: current_seller,
      connections: props.dig(:account_status, :social_connections_for_review),
      surface: "account_review",
      skip: impersonating?,
    )
    render inertia: "Settings/Payments/Show", props:
  end

  def update
    drop_malformed_payout_params
    unless current_seller.email.present?
      return redirect_with_error("You have to confirm your email address before you can do that.")
    end
    return unless current_seller.fetch_or_build_user_compliance_info.country.present?

    # Block requests that would *change* a country field to a territory we model as a US state (PR),
    # but allow unmigrated PR sellers (country: "Puerto Rico") to submit other settings changes — their
    # form echoes back the current country value, which must not be treated as an attempted bypass. The
    # other outlying areas are valid PayPal payout countries and are allowed. See issue
    # gumroad-private#394.
    current_uci = current_seller.alive_user_compliance_info
    attempted_territory_change = [
      [params.dig(:user, :updated_country_code), current_uci&.legal_entity_country_code],
      [params.dig(:user, :country),              current_uci&.country_code],
      [params.dig(:user, :business_country),     current_uci&.business_country_code],
    ].any? do |submitted, current|
      submitted.present? &&
        submitted != current &&
        Compliance::Countries::US_OUTLYING_AREAS_AS_STATES.include?(submitted)
    end
    if attempted_territory_change
      return redirect_with_error("Puerto Rico is not a valid compliance country. Select United States and Puerto Rico as your state.")
    end

    # Same carve-out as above. The form echoes business_country with the same fallback the presenter uses.
    attempted_french_territory = [
      [params.dig(:user, :updated_country_code), current_uci&.legal_entity_country_code],
      [params.dig(:user, :business_country),     current_uci&.business_country_code || current_uci&.country_code],
    ].any? do |submitted, current|
      submitted.present? &&
        submitted != current &&
        Compliance::Countries::FRENCH_OVERSEAS_DEPARTMENTS_AS_FRANCE.include?(submitted)
    end
    if attempted_french_territory
      return redirect_with_error(FRENCH_OVERSEAS_DEPARTMENT_MESSAGE)
    end

    # `country` is a business representative's own residence, so it is judged by the legal country the
    # save leaves behind. A real country change returns before the save, so it is left to the guard above.
    updated_country_code = params.dig(:user, :updated_country_code)
    changing_country = updated_country_code.present? && updated_country_code != current_uci&.legal_entity_country_code
    if current_uci && !changing_country
      business_after_save, legal_country_after_save = account_type_and_legal_country_code_after_save(current_uci)
      if legal_country_after_save != current_uci.legal_entity_country_code &&
         Compliance::Countries::FRENCH_OVERSEAS_DEPARTMENTS_AS_FRANCE.include?(legal_country_after_save)
        return redirect_with_error(current_uci.is_business? && !business_after_save ? FRENCH_OVERSEAS_DEPARTMENT_SWITCH_MESSAGE : FRENCH_OVERSEAS_DEPARTMENT_MESSAGE)
      end
    end

    compliance_info = current_seller.fetch_or_build_user_compliance_info

    if updated_country_code.present? && updated_country_code != compliance_info.legal_entity_country_code
      begin
        # Changing countries replaces the payout and identity records. Warn about edits
        # that this early return discards, even when they belong to other settings.
        details_discarded = newly_submitted_details_discarded_by_country_change?(compliance_info)
        UpdateUserCountry.new(new_country_code: updated_country_code, user: current_seller).process
        log_payout_settings_update_by_non_owner
        new_country = Compliance::Countries.mapping[updated_country_code] || updated_country_code
        if details_discarded
          flash[:country_change_warning] = "Your country is now #{new_country}. We didn’t save your other changes."
        else
          flash[:notice] = "Country changed to #{new_country}."
        end
        return redirect_to settings_payments_path, status: :see_other
      rescue UpdateUserCountry::PayoutInProcessingError
        return redirect_with_error("You have a payout in progress. You can change your country once it has been processed.")
      rescue => e
        ErrorNotifier.notify("Update country failed for user #{current_seller.id} (from #{compliance_info.country_code} to #{updated_country_code}): #{e}")
        return redirect_with_error("Country update failed")
      end
    end

    business_after_save, legal_country_after_save = account_type_and_legal_country_code_after_save(compliance_info)
    if Compliance::Countries::USA.alpha2 == legal_country_after_save
      zip_code = params.dig(:user, business_after_save ? :business_zip_code : :zip_code).presence
      if zip_code
        unless UsZipCodes.identify_state_code(zip_code).present?
          return redirect_with_error("You entered a ZIP Code that doesn't exist within your country.")
        end
      end
    end

    military_zip_field = military_zip_fields(compliance_info).first
    if military_zip_field
      # Stripe rejects military ZIP codes in the background, after the save has already looked successful.
      return redirect_with_error(MILITARY_ZIP_MESSAGE, field: military_zip_field)
    end

    is_changing_payout_method = params[:payment_address].present? ||
                                 params[:card].present? ||
                                 (params[:bank_account].present? &&
                                   (params[:bank_account][:account_number].present? || params[:bank_account][:account_holder_full_name].present?))

    if is_changing_payout_method
      payout_type = if params[:payment_address].present?
        "PayPal"
      elsif params[:card].present?
        "debit card"
      else
        "bank account"
      end

      if params.dig(:user, :country) == Compliance::Countries::ARE.alpha2 && !params.dig(:user, :is_business) && payout_type != "PayPal"
        return redirect_with_error("Individual accounts from the UAE are not supported. Please use a business account.")
      end
      if current_seller.has_stripe_account_connected?
        return redirect_with_error("You cannot change your payout method to #{payout_type} because you have a stripe account connected.")
      end
      # Checked by instrument, not payout_type: UpdatePayoutMethod saves a card or account number even when
      # payment_address is also sent, and a holder-name-only bank_account just renames the existing bank.
      new_stripe_payout_type = if params[:card].present?
        "debit card"
      elsif params.dig(:bank_account, :account_number).present?
        "bank account"
      end
      if new_stripe_payout_type && current_seller.stripe_account.blank? && current_seller.stripe_connect_blocks_managed_account?
        # No managed Stripe account is created next to this Connect row, and saving this would stop the PayPal rail.
        return redirect_with_error("We can't set up #{new_stripe_payout_type} payouts for your account yet. Your current payout method has not been changed. Please contact support.")
      end
    end

    # Until Stripe fixes the agreement, the new country and the bank that depends on it must save together.
    new_account = current_seller.stripe_account.blank?
    bank_country_change = new_account && params.dig(:bank_account, :account_number).present? &&
                          legal_country_after_save.present? && legal_country_after_save != compliance_info.legal_entity_country_code
    check_military_zip = new_account && !current_seller.stripe_connect_blocks_managed_account? && stored_military_zip_field(compliance_info).present?
    create_stripe_account = false
    military_zip_field = nil
    compliance_error = nil
    with_transaction_if(bank_country_change || check_military_zip) do
      current_seller.tos_agreements.create!(ip: request.remote_ip) if new_account || !submitted_tax_id?

      return unless update_payout_method(legal_country_after_save)

      # Log the audit note as soon as the payout method has actually changed —
      # not only at the end of the action — so a later validation failure
      # (compliance info, payout threshold) can't leave a completed payout
      # method change without an attribution record.
      log_payout_settings_update_by_non_owner if is_changing_payout_method

      result = UpdateUserComplianceInfo.new(compliance_params: params[:user], user: current_seller).process
      unless result[:success]
        compliance_error = result[:error_message]
        raise ActiveRecord::Rollback if bank_country_change
        next
      end

      if bank_country_change && current_seller.reload.alive_user_compliance_info&.legal_entity_country_code != legal_country_after_save
        compliance_error = "We could not save your country. Check your country and try again."
        raise ActiveRecord::Rollback
      end

      log_payout_settings_update_by_non_owner if params[:user].present?

      payout_preference_params = params.permit(:payouts_paused_by_user, :payout_threshold_cents, :payout_frequency, :disable_buyer_local_currency, :disable_buyer_currency_rounding)
      payout_threshold_cents = payout_preference_params[:payout_threshold_cents]
      if payout_threshold_cents.present? && payout_threshold_cents.to_i < current_seller.minimum_payout_threshold_cents
        return redirect_with_error("Your payout threshold must be at least #{current_seller.formatted_payout_minimum(current_seller.minimum_payout_threshold_cents)}.") if current_seller.local_payout_minimum
        return redirect_with_error("Your payout threshold must be greater than the minimum payout amount")
      end
      if payout_threshold_cents.present? && current_seller.local_payout_minimum
        # Storing today's USD value of a local minimum would hold the seller to it after the rate moves.
        chosen = payout_threshold_cents.to_i > current_seller.minimum_payout_threshold_cents
        payout_preference_params = payout_preference_params.merge(
          payout_threshold_cents: (payout_threshold_cents if chosen),
          payout_threshold_chosen_by_seller: chosen
        )
      elsif payout_threshold_cents.present? && current_seller.payout_threshold_cents.to_i > Payouts::MIN_AMOUNT_CENTS && payout_threshold_cents.to_i == Payouts::MIN_AMOUNT_CENTS
        # A page opened before a deploy can still submit the $100 default on unrelated saves.
        payout_preference_params = payout_preference_params.merge(payout_threshold_chosen_by_seller: true)
      end

      # `update` saves the whole `flags` integer, and `current_seller` was loaded when this request
      # began. A Stripe `account.updated` webhook that pauses or resumes payouts while the payout
      # method is being saved would have its bit put back by that stale copy: a resume undone this
      # way leaves `payouts_paused_internally` set with `payouts_paused_by` nil, which reads as an
      # admin pause and is skipped by ReconcileStripePayoutsPauseForSellerJob. Lock and reload the
      # row first so only the preferences submitted here change.
      preferences_saved = current_seller.with_lock { current_seller.update(payout_preference_params) }
      unless preferences_saved
        return redirect_with_error(current_seller.errors.full_messages.first)
      end

      # Log right after the settings write succeeds — not at the end of the
      # action — so a later Stripe merchant-account failure can't leave a
      # completed change unattributed, and only when a payout preference was
      # actually submitted, so a request that changed nothing here doesn't
      # record a false audit entry.
      log_payout_settings_update_by_non_owner if payout_preference_params.to_h.any?

      create_stripe_account = current_seller.active_bank_account && current_seller.native_payouts_supported? && !current_seller.stripe_connect_blocks_managed_account? && !StripeMerchantAccountManager.blocks_new_managed_account?(current_seller)
      if create_stripe_account
        military_zip_field = stored_military_zip_field(current_seller.fetch_or_build_user_compliance_info)
        raise ActiveRecord::Rollback if military_zip_field
      end
    end
    if compliance_error
      current_seller.comments.create!(author_id: GUMROAD_ADMIN_ID, comment_type: :note, content: compliance_error)
      return redirect_with_error(compliance_error)
    end
    return redirect_with_error(MILITARY_ZIP_MESSAGE, field: military_zip_field) if military_zip_field

    # Once the user has submitted all their information, and a bank account record was created for them,
    # we can create a stripe merchant account for them if they don't already have one.
    if create_stripe_account
      begin
        StripeMerchantAccountManager.create_account(current_seller)
      rescue Stripe::StripeError, MerchantRegistrationUserNotReadyError => e
        if e.is_a?(Stripe::InvalidRequestError) && e.code == "postal_code_invalid"
          country = current_seller.fetch_or_build_user_compliance_info.legal_entity_country
          weeks = RetryStripeRejectedPayoutSetupsJob::RETRY_WINDOW_WEEKS
          return redirect_with_error("We couldn't verify the postal code you entered for #{country}. Please double-check it — but if you're sure it's correct (for example, a newly built address), you don't need to do anything. New postal codes can take a few days to a few weeks to reach our payment partner's records, so we'll automatically re-check yours once a week for up to #{weeks} weeks, and only reach out if we still can't verify it.")
        end
        if e.is_a?(MerchantRegistrationUserNotReadyError)
          return redirect_with_error("Bank payouts are not supported in your country yet. Please use PayPal instead.")
        end
        # Stripe's own directory-miss wording names neither the value it refused nor which field it
        # came from, and this is the path a first-time payout setup fails on.
        directory_miss = StripeMerchantAccountManager.bank_directory_miss_seller_message(e, current_seller.active_bank_account)
        return redirect_with_error(directory_miss) if directory_miss
        # Everything else Stripe refuses at account-creation time used to fall through to its raw
        # message, which quotes the value without naming the rule — or to nothing at all, leaving a
        # "Thanks! You're all set." page with no payout rail behind it (gumroad-private#1777).
        rejection_message = StripeMerchantAccountManager.payout_setup_rejection_seller_message(e, current_seller)
        return redirect_with_error(rejection_message) if rejection_message
        no_verdict_message = StripeMerchantAccountManager.no_verdict_seller_message(e)
        return redirect_with_error(no_verdict_message) if no_verdict_message
        return redirect_with_error(e.try(:message) || "Something went wrong.")
      rescue MerchantRegistrationUserAlreadyHasAccountError
        # A concurrent submit (double-tap, retry, another tab) won the race between the guard above and
        # create_account's re-check under the user lock. That request owns the outcome, so report
        # status instead of 500ing.
        return redirect_with_error(PAYOUT_SETUP_ALREADY_UNDERWAY_MESSAGE, status: "info")
      end
    end

    if flash[:notice].blank?
      flash[:notice] = "Thanks! You're all set."
    end

    redirect_to settings_payments_path, status: :see_other
  end

  def set_country
    compliance_info = current_seller.fetch_or_build_user_compliance_info
    return head :forbidden if compliance_info.country.present?
    return head :forbidden if Compliance::Countries::US_OUTLYING_AREAS_AS_STATES.include?(params[:country])
    if Compliance::Countries::FRENCH_OVERSEAS_DEPARTMENTS_AS_FRANCE.include?(params[:country])
      return render json: { error: FRENCH_OVERSEAS_DEPARTMENT_MESSAGE }, status: :forbidden
    end

    compliance_info.dup_and_save! do |new_compliance_info|
      new_compliance_info.country = ISO3166::Country[params[:country]]&.common_name

      new_currency_type = Country.new(new_compliance_info.country_code).default_currency
      if new_currency_type && new_currency_type != current_seller.currency_type
        current_seller.currency_type = new_currency_type
        current_seller.save!
      end
    end

    log_payout_settings_update_by_non_owner("Compliance country set")
  end

  def opt_in_to_au_backtax_collection
    # Just rudimentary validation on the name here. We want an honest attempt at putting their name, but we don't want a meaningless string of characters.
    if current_seller.alive_user_compliance_info&.legal_entity_name && current_seller.alive_user_compliance_info.legal_entity_name.length != params["signature"].length
      return render json: { success: false, error: "Please enter your exact name." }
    end

    BacktaxAgreement.create!(user: current_seller,
                             jurisdiction: BacktaxAgreement::Jurisdictions::AUSTRALIA,
                             signature: params["signature"])

    log_payout_settings_update_by_non_owner("Australia backtax collection agreement signed")

    render json: { success: true }
  end

  def paypal_connect
    # Single use: the id was minted for this browser when the seller pressed Connect, so a link someone
    # else made cannot reach this action with a matching value. gumroad-private#5412.
    expected_tracking_id = session.delete(:paypal_connect_tracking_id)

    if params[:merchantIdInPayPal].blank? || params[:merchantId].blank? || expected_tracking_id.blank? ||
        !ActiveSupport::SecurityUtils.secure_compare(expected_tracking_id.to_s, params[:merchantId].to_s) ||
        current_seller.external_id != params[:merchantId].split("-")[0]
      redirect_to checkout_form_path, notice: "There was an error connecting your PayPal account with Gumroad."
      return
    end

    # Connecting another PayPal account replaces the current one, so the disconnect rule applies here too.
    if !current_seller.paypal_disconnect_allowed? &&
        current_seller.merchant_accounts.alive.paypal.charge_processor_verified
                      .where.not(charge_processor_merchant_id: params[:merchantIdInPayPal]).exists?
      return redirect_to checkout_form_path, alert: "Your PayPal account was not changed. Active subscriptions or preorders still use it, so you can't switch to a different one. To update its permissions, reconnect the same account."
    end

    meta = params.slice(:merchantId, :permissionsGranted, :accountStatus, :consentStatus, :productIntentID, :isEmailConfirmed)

    message = PaypalMerchantAccountManager.new.update_merchant_account(
      user: current_seller,
      paypal_merchant_id: params[:merchantIdInPayPal],
      meta:,
      send_email_confirmation_notification: false
    )

    log_payout_settings_update_by_non_owner("PayPal account connection updated")

    redirect_to checkout_form_path, notice: message
  end

  def remove_credit_card
    if current_seller.remove_credit_card
      log_payout_settings_update_by_non_owner
      head :no_content
    else
      render json: { error: current_seller.errors.full_messages.join(",") }, status: :bad_request
    end
  end

  def remediation
    authorize

    if current_seller.stripe_account.blank?
      redirect_to settings_payments_path, notice: "Thanks! You're all set." and return
    end

    # A rejected account is usually terminal — Stripe won't create an account
    # link for it, so instead of failing with a generic error we send the
    # seller to the Payments page, where the rejection banner explains it.
    # Exception: Stripe sometimes leaves a verification request open on a
    # rejected account (appealable rejection, e.g. Japan `rejected.listed`
    # with a live identity-document request). Those sellers must keep their
    # remediation link, so we only short-circuit when nothing is left open.
    if current_seller.stripe_account.stripe_rejected? &&
       !current_seller.user_compliance_info_requests.requested.exists?
      redirect_to settings_payments_path and return
    end

    has_local_requests = current_seller.user_compliance_info_requests.requested.exists?
    if !has_local_requests && !stripe_account_has_open_requirements?(current_seller.stripe_account)
      redirect_to settings_payments_path, **nothing_open_flash and return
    end

    redirect_to Stripe::AccountLink.create({
                                             account: current_seller.stripe_account.charge_processor_merchant_id,
                                             refresh_url: remediation_settings_payments_url,
                                             return_url: verify_stripe_remediation_settings_payments_url,
                                             type: remediation_link_type(current_seller.stripe_account),
                                           }).url, allow_other_host: true
  rescue Stripe::StripeError => e
    sync_stripe_disabled_reason(current_seller.stripe_account) if e.is_a?(Stripe::InvalidRequestError) && current_seller.stripe_account.stripe_disabled_reason.blank?

    # Stripe refuses to create account links for rejected accounts. That's an
    # expected terminal state, not a bug: the Payments page already shows a
    # rejection banner explaining what happened (and the sync above ensures the
    # banner has the disabled reason). So for this specific error we skip the
    # Sentry alert and the "contact support" flash — the seller just lands back
    # on the page with the explanation.
    if rejected_account_link_error?(e)
      redirect_to settings_payments_path and return
    end

    ErrorNotifier.notify(e, context: { user_id: current_seller.id })
    redirect_to settings_payments_path, alert: "We couldn't open the verification page. Please contact support."
  end

  def verify_stripe_remediation
    safe_redirect_to settings_payments_path and return if current_seller.stripe_account.blank?

    begin
      stripe_account = Stripe::Account.retrieve(current_seller.stripe_account.charge_processor_merchant_id)
    rescue Stripe::StripeError => e
      ErrorNotifier.notify(e, context: { user_id: current_seller.id })
      safe_redirect_to settings_payments_path and return
    end
    if StripeMerchantAccountManager::LIVE_NON_INDIVIDUAL_BUSINESS_TYPES.include?(stripe_account["business_type"]) &&
       StripeMerchantAccountManager.live_business_type_reconcilable?(current_seller)
      current_seller.with_lock { StripeMerchantAccountManager.reconcile_live_business_type(current_seller, stripe_account:) }
      # Flipping the type back changes what Stripe has due, and a repair that reports an error may still have
      # been applied, so re-read whenever one was attempted instead of trusting the first read.
      begin
        stripe_account = Stripe::Account.retrieve(current_seller.stripe_account.charge_processor_merchant_id)
      rescue Stripe::StripeError => e
        ErrorNotifier.notify(e, context: { user_id: current_seller.id })
        safe_redirect_to settings_payments_path and return
      end
    end
    requirements = stripe_account["requirements"] || {}
    future_requirements = stripe_account["future_requirements"] || {}

    hard_requirements_clear = requirements["currently_due"].blank? && requirements["past_due"].blank? &&
                              future_requirements["currently_due"].blank? && future_requirements["past_due"].blank?
    if hard_requirements_clear
      # We're marking the pending compliance request as provided on our end here if it is no longer due on Stripe.
      # We'll get a account.updated webhook event and mark these requests as provided there as well,
      # but doing it here instead of waiting on the webhook, so that the respective compliance request notice is removed
      # from the page immediately.
      pending_requests = current_seller.user_compliance_info_requests.requested
      if pending_requests.exists?
        pending_requests.each(&:mark_provided!)
        log_payout_settings_update_by_non_owner("Stripe remediation information submitted")
      end
    end

    nothing_open_on_stripe = hard_requirements_clear &&
                             requirements["eventually_due"].blank? &&
                             future_requirements["eventually_due"].blank?
    if nothing_open_on_stripe
      flash.merge!(nothing_open_flash(review_still_open: stripe_review_has_no_exit?(stripe_account, requirements)))
    end

    safe_redirect_to settings_payments_path
  end

  private
    # The Payments form sends `bank_account` and `card` as objects, `payment_address` as a String,
    # `user` as an object of scalar fields, and a date of birth as a year, month and day number.
    # A forged request can send any other shape (a bare String, an Array, a nested hash, a boolean
    # or number where text belongs). Each one reached an indexed read, `.strip`, `.to_i` or `.gsub`
    # and raised TypeError/NoMethodError (500), and a non-String country code or name was written
    # to the compliance record as-is (Sentry GUMROAD-2NK). A value of the wrong shape reads as
    # absent, so the rest of the save goes on unchanged.
    def drop_malformed_payout_params
      params.delete(:bank_account) unless params[:bank_account].is_a?(ActionController::Parameters)
      params.delete(:card) unless params[:card].is_a?(ActionController::Parameters)
      params.delete(:user) unless params[:user].is_a?(ActionController::Parameters)
      params.delete(:payment_address) unless params[:payment_address].is_a?(String)
      drop_malformed_user_params
    end

    TEXT_USER_FIELDS = %w[
      first_name last_name first_name_kanji last_name_kanji first_name_kana last_name_kana
      street_address building_number building_number_kana street_address_kanji street_address_kana
      city city_kana state zip_code country updated_country_code business_country
      business_name business_name_kanji business_name_kana business_type
      business_street_address business_building_number business_building_number_kana
      business_street_address_kanji business_street_address_kana business_city business_city_kana
      business_state business_zip_code business_phone job_title nationality business_vat_id_number
      phone dba individual_tax_id ssn_last_four business_tax_id
    ].freeze
    private_constant :TEXT_USER_FIELDS

    def drop_malformed_user_params
      user_params = params[:user]
      return unless user_params.is_a?(ActionController::Parameters)

      user_params.each_key.to_a.each do |key|
        value = user_params[key]
        keep = if TEXT_USER_FIELDS.include?(key.to_s)
          value.is_a?(String)
        elsif %w[dob_year dob_month dob_day].include?(key.to_s)
          value.is_a?(String) || value.is_a?(Integer)
        else
          value.is_a?(String) || value.is_a?(Integer) || value == true || value == false
        end
        user_params.delete(key) unless keep
      end
    end

    # Identity fields the Payments form submits for the seller. Rather than keeping a second,
    # hand-written list that silently goes stale whenever the form gains a field (nationality,
    # job title, business type, the Japanese kana/kanji name and address fields, ...), reuse the
    # exact set that UpdateUserComplianceInfo saves — if a field can be saved from this form, a
    # country change can discard it, so it belongs here. Each one is compared against the stored
    # compliance record below: the form loads every stored value and posts it all back on save,
    # so a field being *present* does not mean the seller just typed it — only a value that
    # DIFFERS from what is stored is new input that the country change is about to throw away.
    IDENTITY_FIELDS_CLEARED_BY_COUNTRY_CHANGE = UpdateUserComplianceInfo::SIMPLE_COMPLIANCE_INFO_FIELDS

    # Tax IDs are stored encrypted and echoed back to the form as a masked placeholder (bullets),
    # so a masked value is the stored one coming back and anything else is freshly typed.
    TAX_ID_FIELDS = %i[individual_tax_id ssn_last_four business_tax_id].freeze

    # Payout preferences (pause switch, schedule, threshold, buyer-currency toggles) are saved on
    # the seller further down this same action, so the country-change early return drops them too.
    # The page loads the stored values and posts them back on every save, so — as with the identity
    # fields — only a value that differs from the stored one is something the seller just changed.
    BOOLEAN_PAYOUT_PREFERENCES_CLEARED_BY_COUNTRY_CHANGE = %i[
      payouts_paused_by_user disable_buyer_local_currency disable_buyer_currency_rounding
    ].freeze

    def submitted_tax_id?
      TAX_ID_FIELDS.any? do |field|
        value = params.dig(:user, field)
        value.present? && !value.to_s.match?(UpdateUserComplianceInfo::MASKED_TAX_ID_PATTERN)
      end
    end

    # The form also sends stored values. Only warn about edits the seller just made (gumroad-private#1411).
    def newly_submitted_details_discarded_by_country_change?(compliance_info)
      # A card and a bank account number are never echoed back into the form — the page only ever
      # shows a masked visual — so their presence always means the seller typed them now.
      return true if params[:card].present?
      return true if params.dig(:bank_account, :account_number).present?

      # The account holder name IS echoed back from the saved bank account, so only a changed one
      # counts. With no bank account on file there is nothing to echo, so any name is new input.
      submitted_holder_name = params.dig(:bank_account, :account_holder_full_name)
      if submitted_holder_name.present?
        return true if submitted_holder_name.to_s != current_seller.active_bank_account&.account_holder_full_name.to_s
      end

      # The PayPal address IS echoed back, so only a changed one counts.
      return true if params[:payment_address].present? && params[:payment_address] != current_seller.payment_address

      return true if submitted_payout_preferences_differ?

      user_params = params[:user]
      return false if user_params.blank?

      return true if IDENTITY_FIELDS_CLEARED_BY_COUNTRY_CHANGE.any? do |field|
        user_params[field].present? && user_params[field].to_s != compliance_info.public_send(field).to_s
      end

      return true if submitted_tax_id?

      return true if submitted_business_status_differs?(user_params, compliance_info)
      return true if submitted_business_country_differs?(user_params, compliance_info)

      submitted_birthday_differs?(user_params, compliance_info)
    end

    # Payout preferences live on the seller, not the compliance record, and are written further
    # down this action — after the country-change early return. Compare each against the stored
    # value so the echoed form state does not count as new input. The booleans arrive as JSON
    # true/false and are stored as booleans; the schedule is a string; the threshold is an integer
    # submitted as a string.
    def submitted_payout_preferences_differ?
      boolean_caster = ActiveModel::Type::Boolean.new
      changed_boolean = BOOLEAN_PAYOUT_PREFERENCES_CLEARED_BY_COUNTRY_CHANGE.any? do |preference|
        submitted = params[preference]
        next false if submitted.nil?

        boolean_caster.cast(submitted) != boolean_caster.cast(current_seller.public_send(preference))
      end
      return true if changed_boolean

      if params[:payout_frequency].present? && params[:payout_frequency].to_s != current_seller.payout_frequency.to_s
        return true
      end

      payout_threshold_cents = params.permit(:payout_threshold_cents)[:payout_threshold_cents]
      payout_threshold_cents.present? &&
        payout_threshold_cents.to_i != current_seller.effective_payout_threshold_cents.to_i
    end

    # The individual/business toggle is saved by an ordinary settings update, so flipping it in the
    # same request as a country change loses it too: the country change builds a fresh compliance
    # record and the toggle is never read. The form posts the stored value back on every save, so
    # only a value that differs from what is stored counts as something the seller just changed.
    def submitted_business_status_differs?(user_params, compliance_info)
      submitted = user_params[:is_business]
      return false if submitted.nil?

      ActiveModel::Type::Boolean.new.cast(submitted) != compliance_info.is_business?
    end

    # Mirrors UpdateUserComplianceInfo#assign_compliance_params: country fields are written only when the
    # raw is_business param is truthy ("off" is, JSON false is not), and an unknown code clears the field.
    def account_type_and_legal_country_code_after_save(compliance_info)
      user_params = params[:user] || {}
      country_code_after_save = lambda do |field, stored|
        submitted = user_params[field]
        next stored unless user_params[:is_business] && submitted.present?
        submitted if Compliance::Countries.mapping.key?(submitted)
      end
      is_business = user_params[:is_business].nil? ? compliance_info.is_business? : ActiveModel::Type::Boolean.new.cast(user_params[:is_business])
      business_country_code = country_code_after_save.call(:business_country, compliance_info.business_country_code)
      [is_business, (business_country_code if is_business) || country_code_after_save.call(:country, compliance_info.country_code)]
    end

    # When the account is a business, the Country dropdown writes the `country` param (and the
    # separate business address block writes `business_country`) instead of `updated_country_code`.
    # UpdateUserComplianceInfo only persists those two while the account is a business, so mirror
    # that condition here rather than flagging the individual case, where the country change is
    # already the thing being processed. The stored values are country NAMES, so compare against
    # the same mapping the service writes.
    def submitted_business_country_differs?(user_params, compliance_info)
      submitting_as_business = if user_params[:is_business].nil?
        compliance_info.is_business?
      else
        ActiveModel::Type::Boolean.new.cast(user_params[:is_business])
      end
      return false unless submitting_as_business

      %i[country business_country].any? do |field|
        submitted = user_params[field]
        submitted.present? &&
          Compliance::Countries.mapping[submitted] != compliance_info.public_send(field)
      end
    end

    def submitted_birthday_differs?(user_params, compliance_info)
      return false if user_params[:dob_year].blank? || user_params[:dob_year].to_i.zero?

      submitted = Date.new(user_params[:dob_year].to_i, user_params[:dob_month].to_i, user_params[:dob_day].to_i)
      submitted != compliance_info.birthday
    rescue Date::Error
      # An unparseable date is not something the seller can have had stored, so treat it as new
      # input rather than blowing up the country change over a message-wording detail.
      true
    end

    # The form echoes stored fields back, so an unchanged ZIP is skipped and a stored military ZIP can't lock
    # the seller out of unrelated settings, unless this save switches the account type or the stored country.
    # Country and business status resolve as UpdateUserComplianceInfo does.
    def military_zip_fields(compliance_info)
      us_code = Compliance::Countries::USA.alpha2
      submitted = params[:user]
      return [] if submitted.blank?

      business = submitted[:is_business].nil? ? compliance_info.is_business? : ActiveModel::Type::Boolean.new.cast(submitted[:is_business])
      account_type_changed = business != compliance_info.is_business?
      # A business record without its own country is validated under the personal country (legal_entity_country).
      stored_business_country_code = compliance_info.business_country_code.presence || compliance_info.country_code
      fields = if business
        [
          [:business_zip_code, submitted[:business_country].presence || stored_business_country_code, stored_business_country_code],
          [:zip_code, submitted[:country].presence || compliance_info.country_code, compliance_info.country_code],
        ]
      else
        [[:zip_code, compliance_info.country_code, compliance_info.country_code]]
      end

      fields.filter_map do |field, country_code, stored_country_code|
        next unless country_code == us_code && submitted[field].present?

        newly_sent = account_type_changed || stored_country_code != us_code
        changed = submitted[field].to_s.strip != compliance_info.public_send(field).to_s.strip
        field if (newly_sent || changed) && MILITARY_STATES.include?(UsZipCodes.identify_state_code(submitted[field]))
      end
    end

    def stored_military_zip_field(compliance_info)
      us_code = Compliance::Countries::USA.alpha2
      fields = if compliance_info.is_business?
        [
          [:business_zip_code, compliance_info.business_country_code.presence || compliance_info.country_code],
          [:zip_code, compliance_info.country_code],
        ]
      else
        [[:zip_code, compliance_info.country_code]]
      end

      fields.find { |field, country_code| country_code == us_code && MILITARY_STATES.include?(UsZipCodes.identify_state_code(compliance_info.public_send(field))) }&.first
    end

    def with_transaction_if(condition, &block)
      condition ? ActiveRecord::Base.transaction(&block) : yield
    end

    def update_payout_method(legal_country_after_save)
      result = UpdatePayoutMethod.new(user_params: params, seller: current_seller, legal_country_after_save:).process

      return true if result[:success]

      error_message = case result[:error]
                      when :check_card_information_prompt
                        "Please check your card information, we couldn't verify it."
                      when :credit_card_error
                        TextScrubber.plain_text(result[:data])
                      when :bank_account_error
                        TextScrubber.plain_text(result[:data])
                      when :account_number_does_not_match
                        "The account numbers do not match."
                      when :provide_valid_email_prompt
                        "Please provide a valid email address."
                      when :provide_ascii_only_email_prompt
                        "Email address cannot contain non-ASCII characters"
                      when :paypal_payouts_not_supported
                        "PayPal payouts are not supported in your country."
                      when :paypal_address_permanently_refused
                        "PayPal won't accept payouts to that account. Please use a different PayPal account."
                      when :paypal_switch_loses_bank_rail
                        "Switching to PayPal permanently removes bank payouts for your account. Please confirm the change to continue."
                      when :confirm_balance_forfeit
                        "PayPal was not saved as your payout method. Click Update settings again to see the balance you would forfeit, then confirm."
                      when :concurrent_payout_method_change
                        "Another change was submitted at the same time. Please try again."
      end

      redirect_with_error(error_message, field: result[:field])
      false
    end

    # `field` names the form input the error is about, so the page can flag it and not only the banner.
    # `status: "info"` keeps the banner in place but drops the danger styling, for outcomes the seller
    # has nothing to fix.
    def redirect_with_error(error_message, field: nil, status: nil)
      errors = { base: [error_message] }
      errors[:field] = field.to_s if field.present?
      errors[:status] = status if status.present?
      redirect_to settings_payments_path, inertia: { errors: }
    end

    def authorize
      super(current_seller_policy)
    end

    def current_seller_policy
      [:settings, :payments, current_seller]
    end

    # Any failure here must not cost the seller the page.
    def enqueue_live_business_type_reconcile
      return unless StripeMerchantAccountManager.live_business_type_reconcilable?(current_seller)
      return unless $redis.set(RedisKey.stripe_live_business_type_reconcile_throttle(current_seller.id), 1,
                               nx: true, ex: LIVE_BUSINESS_TYPE_RECONCILE_THROTTLE.to_i)

      ReconcileStripeLiveBusinessTypeJob.perform_async(current_seller.id)
    rescue => e
      ErrorNotifier.notify(e, context: { user_id: current_seller.id })
    end

    def sync_stripe_disabled_reason(merchant_account)
      stripe_account = Stripe::Account.retrieve(merchant_account.charge_processor_merchant_id)
      disabled_reason = stripe_account["requirements"]["disabled_reason"]
      merchant_account.update!(stripe_disabled_reason: disabled_reason) if disabled_reason.present?
    rescue Stripe::StripeError, ActiveRecord::ActiveRecordError
    end

    # Matches Stripe's error for trying to create an account link on a rejected
    # account ("An account link cannot be created for this account because the
    # account has been rejected."). Stripe has no error code for this case, so
    # we have to match on the message text.
    def rejected_account_link_error?(error)
      error.is_a?(Stripe::InvalidRequestError) &&
        error.message.to_s.include?("account link cannot be created") &&
        error.message.to_s.include?("rejected")
    end

    # "You're all set" is only true when nothing is open ANYWHERE. Stripe can pause
    # payouts with every requirement list empty (`disabled_reason: "other"`, an
    # intervention Stripe raises and resolves out of band), and that state satisfies
    # every check above while the seller still cannot be paid. Telling them they are
    # fine is the dead end this branch exists to avoid, so the Stripe-side pause wins.
    # Likewise on the return leg of a `stripe_review_has_no_exit?` link: the seller
    # just came back from Stripe with that review still open.
    def nothing_open_flash(review_still_open: false)
      if current_seller.payouts_paused_internally? &&
         current_seller.payouts_paused_by_source == User::PAYOUT_PAUSE_SOURCE_STRIPE
        { alert: "Stripe has paused payouts on your account and hasn't told us what it needs. " \
                 "There's nothing for you to submit right now." }
      elsif review_still_open
        # `info`, not `alert`: the seller has nothing to submit, and the red error chrome on a
        # "nothing to do" message reads as a fault they have to fix.
        { info: "Stripe is still reviewing your account. There's nothing more for you to submit right now." }
      else
        { notice: "Thanks! You're all set." }
      end
    end

    def stripe_account_has_open_requirements?(merchant_account)
      stripe_account = stripe_account_for_remediation(merchant_account)
      requirements = stripe_account["requirements"] || {}
      future_requirements = stripe_account["future_requirements"] || {}

      return true if [
        requirements["currently_due"],
        requirements["past_due"],
        requirements["eventually_due"],
        future_requirements["currently_due"],
        future_requirements["past_due"],
        future_requirements["eventually_due"],
      ].any?(&:present?)

      stripe_review_has_no_exit?(stripe_account, requirements)
    rescue Stripe::StripeError => e
      ErrorNotifier.notify(e, context: { user_id: current_seller.id })
      false
    end

    # Memoized so the open-requirements check and the link-type decision share one read.
    def stripe_account_for_remediation(merchant_account)
      @stripe_account_for_remediation ||= Stripe::Account.retrieve(merchant_account.charge_processor_merchant_id)
    end

    # Use onboarding to collect documents, liveness checks and fresh consent.
    # For edits, avoid asking sellers to link a Stripe account they may not know they have.
    VERIFICATION_ACTION_REQUIREMENT = /\.verification\.(?:(?:additional_)?document|proof_of_liveness)\z/

    def remediation_link_type(merchant_account)
      requirements = stripe_account_for_remediation(merchant_account)["requirements"] || {}
      due = Array(requirements["currently_due"]) + Array(requirements["past_due"])

      return "account_onboarding" if due.intersect?(StripeMerchantAccountManager::TOS_ACCEPTANCE_FIELDS)
      due.any? { |requirement| requirement.to_s.match?(VERIFICATION_ACTION_REQUIREMENT) } ? "account_onboarding" : "account_update"
    rescue Stripe::StripeError
      # Picking the type is a refinement; a failed read must not cost the seller their link.
      "account_update"
    end

    # A `pending_verification` entry on its own is Stripe reviewing what the seller submitted
    # and keeps the reassuring redirect. Paired with charges or payouts disabled, empty due
    # lists, no errors and no live deadline, Stripe surfaces nothing the seller can act on from
    # our page, so offer the `account_update` link instead. A deadline already in the past is
    # not a live one: Stripe leaves it behind on reviews that stall with nothing due.
    def stripe_review_has_no_exit?(stripe_account, requirements)
      requirements["pending_verification"].present? &&
        (!stripe_account["charges_enabled"] || stripe_account["payouts_enabled"] == false) &&
        Array(requirements["errors"]).empty? &&
        (requirements["current_deadline"].blank? || Time.zone.at(requirements["current_deadline"].to_i).past?)
    end
end
