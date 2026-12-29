# frozen_string_literal: true

class AffiliateMailer < ApplicationMailer
  include NotifyOfSaleHeaders
  include ActionView::Helpers::TextHelper
  include BasePrice::Recurrence

  layout "layouts/email"

  COLLABORATOR_MAX_PRODUCTS = 5

  def direct_affiliate_invitation(affiliate_id, prevent_sending_invitation_email_to_seller = false)
    # This email is sent via a delayed job, so the affiliate (or all of its
    # products) may have been deleted by the time the job runs. Returning
    # early aborts delivery (ActionMailer produces a NullMail).
    @direct_affiliate = DirectAffiliate.find_by(id: affiliate_id)
    return if @direct_affiliate.nil?
    return if @direct_affiliate.reassignment_blocked?

    @seller = @direct_affiliate.seller
    @seller_name = @direct_affiliate.seller.name_or_username
    @products = @direct_affiliate.enabled_products
                                 .sort_by { -_1[:fee_percent] }
    product = @products.first
    return if product.nil?
    @product_name = @products.one? ? product[:name] : pluralize(@direct_affiliate.products.count, "product")
    @affiliate_percentage_text = if @products.many? && @products.first[:fee_percent] != @products.last[:fee_percent]
      "#{@products.last[:fee_percent]} - #{product[:fee_percent]}%"
    else
      "#{product[:fee_percent]}%"
    end
    @affiliate_referral_url = affiliate_referral_url
    @final_destination_url = @direct_affiliate.final_destination_url

    @subject = "#{@seller_name} has added you as an affiliate."
    params = {
      to: @direct_affiliate.affiliate_user.form_email,
      subject: @subject
    }
    params[:cc] = seller_copy_email(@seller) unless prevent_sending_invitation_email_to_seller

    mail params
  end

  # `direct_affiliate` is true for the email to the direct affiliate of a collab purchase that credits
  # both a collaborator and a direct affiliate; `affiliate` is then the collaborator, who gets the
  # default email.
  def notify_affiliate_of_sale(purchase_id, direct_affiliate = false)
    # A worker's replica read can see the purchase but not the credit created with it, and the render
    # dereferences nil, so the credit has to come back with the purchase from the primary.
    @purchase = ApplicationRecord.connected_to(role: :writing) do
      Purchase.includes(:affiliate_credit, :direct_affiliate_credit).find(purchase_id)
    end
    if direct_affiliate
      return unless @purchase.credits_direct_affiliate?
      @affiliate = @purchase.direct_affiliate
      affiliate_amount_cents = @purchase.direct_affiliate_credit_cents.to_i
    else
      @affiliate = @purchase.affiliate
      affiliate_amount_cents = @purchase.own_affiliate_credit_cents
    end

    if @affiliate.collaborator?
      notify_collaborator_of_sale
    else
      @affiliate_percentage_text = "#{@affiliate.basis_points(product_id: @purchase.link_id) / 100}%"
      @purchase_price_formatted = MoneyFormatter.format(@purchase.price_cents, :usd, no_cents_if_whole: true, symbol: true)
      @affiliate_amount_formatted = MoneyFormatter.format(affiliate_amount_cents, :usd, no_cents_if_whole: true, symbol: true)
      # Not every membership purchase has its subscription attached yet when this job runs, so both
      # the trial date and the recurrence have to come off the association.
      subscription = @purchase.subscription
      @free_trial_end_date = subscription&.free_trial_end_date_formatted
      @recurring_commission_text = if subscription && @purchase.is_original_subscription_purchase?
        "You'll continue to receive a commission once #{recurrence_long_indicator(subscription.recurrence)} as long as the subscription is active."
      end

      if @affiliate.global?
        notify_global_affiliate_of_sale
      else
        notify_direct_affiliate_of_sale
      end
    end
  end

  def notify_direct_affiliate_of_updated_products(affiliate_id)
    @direct_affiliate = DirectAffiliate.find(affiliate_id)
    return if @direct_affiliate.reassignment_blocked?

    @products = @direct_affiliate.enabled_products
                                 .sort_by { -_1[:fee_percent] }
    seller_name = @direct_affiliate.seller.name_or_username

    @subject = "#{seller_name} just updated your affiliated products"
    mail to: @direct_affiliate.affiliate_user.form_email,
         subject: @subject
  end

  def notify_direct_affiliate_of_new_product(affiliate_id, product_id)
    @direct_affiliate = DirectAffiliate.find(affiliate_id)
    return if @direct_affiliate.reassignment_blocked?

    @seller_name = @direct_affiliate.seller.name_or_username
    product = Link.find(product_id)
    @product_name = product.name
    @affiliate_percentage_text = "#{@direct_affiliate.basis_points(product_id:) / 100}%"
    @affiliate_referral_url = @direct_affiliate.referral_url_for_product(product)

    @subject = "#{@seller_name} has added you as an affiliate to #{@product_name}."
    mail to: @direct_affiliate.affiliate_user.form_email,
         subject: @subject
  end

  def direct_affiliate_removal(affiliate_id)
    @direct_affiliate = DirectAffiliate.find_by(id: affiliate_id)
    @seller = @direct_affiliate.seller
    @seller_name = @direct_affiliate.seller.name_or_username

    @subject = "#{@seller_name} just updated your affiliate status"
    mail to: @direct_affiliate.affiliate_user.form_email,
         cc: seller_copy_email(@seller),
         subject: @subject
  end

  def direct_affiliate_removal_by_affiliate_user(affiliate_id)
    @direct_affiliate = DirectAffiliate.find_by(id: affiliate_id)
    return if @direct_affiliate.nil?

    @seller = @direct_affiliate.seller
    @affiliate_user = @direct_affiliate.affiliate_user
    # Only the seller's username is validated on DirectAffiliate, so the affiliate
    # may have neither name nor username.
    @affiliate_user_name = @affiliate_user.name_or_username.presence || "An affiliate"

    @subject = "#{@affiliate_user_name} has left your affiliate program"
    # Only the seller is told: copying the affiliate would show them the seller's account email.
    mail to: @seller.form_email,
         subject: @subject
  end

  def collaborator_creation(collaborator_id)
    @collaborator = Collaborator.find(collaborator_id)
    @seller = @collaborator.seller
    @subject = "#{@collaborator.seller.name_or_username} has added you as a collaborator on Gumroad"
    @max_products = COLLABORATOR_MAX_PRODUCTS

    mail to: @collaborator.affiliate_user.form_email,
         cc: seller_copy_email(@seller),
         subject: @subject
  end

  def collaborator_update(collaborator_id)
    @collaborator = Collaborator.find(collaborator_id)
    @seller = @collaborator.seller
    @subject = "#{@collaborator.seller.name_or_username} has updated your collaborator status on Gumroad"
    @max_products = COLLABORATOR_MAX_PRODUCTS

    mail to: @collaborator.affiliate_user.form_email,
         cc: seller_copy_email(@seller),
         subject: @subject
  end

  def collaboration_ended_by_seller(collaborator_id)
    @collaborator = Collaborator.find(collaborator_id)
    @seller = @collaborator.seller
    @seller_name = @collaborator.seller.name_or_username

    @subject = "#{@seller_name} just updated your collaborator status"
    mail to: @collaborator.affiliate_user.form_email,
         cc: seller_copy_email(@seller),
         subject: @subject
  end
  alias_method :collaborator_removal, :collaboration_ended_by_seller

  def collaboration_ended_by_affiliate_user(collaborator_id)
    @collaborator = Collaborator.find(collaborator_id)
    @affiliate_user = @collaborator.affiliate_user
    @affiliate_user_name = @affiliate_user.name_or_username
    @seller = @collaborator.seller

    @subject = "#{@affiliate_user_name} has ended your collaboration"

    # Only the seller is told: copying the collaborator would show them the seller's account email.
    mail to: @seller.form_email,
         subject: @subject
  end

  def collaborator_invited(collaborator_id)
    @collaborator = Collaborator.find(collaborator_id)
    @inviter = @collaborator.seller
    inviter_name = @inviter.name_or_username
    invitee = @collaborator.affiliate_user

    @max_products = COLLABORATOR_MAX_PRODUCTS

    @subject = "#{inviter_name} has invited you to collaborate on Gumroad"

    mail to: invitee.form_email,
         cc: seller_copy_email(@inviter),
         subject: @subject
  end

  def collaborator_invitation_accepted(collaborator_id)
    collaborator = Collaborator.find(collaborator_id)
    inviter = collaborator.seller
    @invitee = collaborator.affiliate_user
    invitee_name = @invitee.name_or_username

    @subject = "#{invitee_name} has accepted your invitation to collaborate on Gumroad"

    mail to: inviter.form_email,
         subject: @subject
  end

  def collaborator_invitation_declined(collaborator_id)
    collaborator = Collaborator.find(collaborator_id)
    inviter = collaborator.seller
    @invitee = collaborator.affiliate_user
    invitee_name = @invitee.name_or_username

    @subject = "#{invitee_name} has declined your invitation to collaborate on Gumroad"

    mail to: inviter.form_email,
         subject: @subject
  end

  private
    # The affiliate or collaborator sees this address, so prefer the one the seller publishes. An
    # invalid address on the cc line can fail the whole send, so fall back to the account email.
    def seller_copy_email(seller)
      EmailFormatValidator.valid?(seller.support_email) ? seller.support_email : seller.form_email
    end

    def notify_direct_affiliate_of_sale
      @seller = @purchase.seller
      @seller_name = @seller.name_or_username
      @product_name = @purchase.link.name
      @customer_email = @purchase.email

      @subject = "You helped #{@seller_name} make a sale."
      mail to: @affiliate.affiliate_user.form_email,
           subject: @subject,
           template_name: "notify_direct_affiliate_of_sale"
    end

    def notify_global_affiliate_of_sale
      @subject = "🎉 You earned a commission!"
      @seller_name = @purchase.seller.name_or_username
      @product_name = @purchase.link.name

      mail to: @affiliate.affiliate_user.form_email,
           subject: @subject,
           template_name: "notify_global_affiliate_of_sale"
    end

    def notify_collaborator_of_sale
      @product = @purchase.link
      @is_preorder = @purchase.is_preorder_authorization
      @quantity = @purchase.quantity
      @variants = @purchase.variants_list
      @variants_count = @purchase.variant_names&.count || 0
      @buyer_email = @purchase.email.presence || @purchase.purchaser&.email
      # The balance credits the cut MINUS the collaborator's share of the Gumroad fee, so show that
      # deduction; a bare "Your cut" overstates what actually lands in the balance.
      # A free trial is not charged, so its credit is only posted when the trial converts.
      @fee_share_cents = @purchase.is_free_trial_purchase? ? 0 : @purchase.affiliate_credit.fee_cents
      @free_trial_end_date = @purchase.subscription&.free_trial_end_date_formatted
      credited_cents = @purchase.own_affiliate_credit_cents
      @cut = MoneyFormatter.format(credited_cents + @fee_share_cents, :usd, no_cents_if_whole: true, symbol: true)
      @fee_share_formatted = MoneyFormatter.format(@fee_share_cents, :usd, no_cents_if_whole: true, symbol: true)
      @credited_formatted = MoneyFormatter.format(credited_cents, :usd, no_cents_if_whole: true, symbol: true)
      # A direct affiliate's commission came off the top before the collaborator's cut was taken, so
      # show it; otherwise "Your cut" reads as a share of the full price.
      if @purchase.credits_direct_affiliate? && @purchase.direct_affiliate_credit.present?
        direct_credit = @purchase.direct_affiliate_credit
        @direct_affiliate_commission_formatted = MoneyFormatter.format(direct_credit.amount_cents + direct_credit.fee_cents, :usd, no_cents_if_whole: true, symbol: true)
        @direct_affiliate_percentage_text = "#{direct_credit.basis_points / 100}%"
      end

      @subject = "You made a sale!"
      set_notify_of_sale_headers(is_preorder: @is_preorder)

      mail to: @affiliate.affiliate_user.form_email,
           subject: @subject,
           template_name: "notify_collaborator_of_sale"
    end

    def affiliate_referral_url
      @direct_affiliate.products.count == 1 && @direct_affiliate.destination_url.blank? ? @direct_affiliate.referral_url_for_product(@direct_affiliate.products.first) : @direct_affiliate.referral_url
    end
end
