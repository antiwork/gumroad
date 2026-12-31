# frozen_string_literal: true

# Lets a seller offer any other seller's product in a cross-sell: finds the product by its URL and
# asks its owner to make the seller an affiliate for it. The owner's approval is what starts the
# offer, so a request on its own never sells anything.
class RequestAffiliateCrossSellService
  DAILY_REQUEST_LIMIT = 10

  attr_reader :error, :error_field

  def initialize(seller:, url:, commission_percentage: nil)
    @seller = seller
    @url = url
    @commission_percentage = commission_percentage
  end

  # The product when this seller may offer it or ask to, otherwise nil with `error` set.
  def product
    return @product if defined?(@product)

    @product = nil
    found = FindProductByUrlService.new(url).perform if Feature.active?(:affiliate_cross_sells, seller)
    @error = ineligible_reason(found)
    @product = found if @error.nil?
  end

  def affiliated?
    product.present? && seller.products_to_cross_sell_as_affiliate.exists?(product.id)
  end

  def open_request
    product && requests_for(product).unattended.last
  end

  # The rate is nil when it is the seller's to propose.
  def terms
    status, basis_points = current_terms
    { status:, commission_percentage: Upsell.commission_percentage(basis_points) }
  end

  # Call inside the transaction that saves the upsell, so neither exists without the other and the
  # owner is only emailed once both do.
  def request!
    # Two saves at once must not send the owner two requests or pass the daily limit. The lock has to
    # be the transaction's first read: an earlier one would hide what the other save committed.
    User.lock.find(seller.id)
    status, current_rate = current_terms
    if current_rate && !confirmed_rate?(current_rate)
      @error_field = :commission_percentage
      return @error = "The commission changed. Review it before saving."
    end
    return unless status == "available"
    return @error = "You can send up to #{DAILY_REQUEST_LIMIT} affiliate requests a day. Please try again tomorrow." if daily_limit_reached?

    basis_points = current_rate || requested_basis_points
    return @error = commission_error if basis_points.nil?

    @requested_published_rate = current_rate.present?
    @request = AffiliateRequest.create(
      seller: product.user,
      requester: seller,
      product:,
      affiliate_basis_points: basis_points,
      name: seller.display_name.truncate(User::MAX_LENGTH_NAME),
      email: seller.email,
      promotion_text: "Wants to offer #{product.name} as an upsell. If you approve, they become an affiliate for this product. They earn #{Upsell.commission_percentage(basis_points)}% when someone buys it at their checkout or through their affiliate link.",
    )
    @error = @request.errors.full_messages.to_sentence if @request.errors.any?
  end

  # Call after that transaction. An owner who approves every request agreed to their own published
  # rate, not to a rate the requester picked, nor to take back an affiliate they removed. A product
  # taken off a live affiliate leaves no trace, so any past affiliation waits for the owner.
  def approve_automatically
    return if product.nil? || product.user.direct_affiliates.exists?(affiliate_user: seller)
    return unless request&.persisted? && @requested_published_rate && Feature.active?(:auto_approve_affiliates, product.user)
    return unless owner_basis_points == request.affiliate_basis_points

    request.approve!
  rescue ActiveRecord::RecordInvalid => e
    # The request stays open for the owner to answer.
    ErrorNotifier.notify(e, affiliate_request_id: request.id)
  end

  private
    attr_reader :seller, :url, :commission_percentage, :request

    def current_terms
      if affiliated?
        affiliate = product.direct_affiliates.alive.find_by(affiliate_user: seller)
        ["affiliated", affiliate.basis_points(product_id: product.id)]
      elsif (pending = open_request)
        ["pending", pending.affiliate_basis_points]
      else
        ["available", owner_basis_points]
      end
    end

    def owner_basis_points
      product && SelfServiceAffiliateProduct.enabled.find_by(product:)&.affiliate_basis_points
    end

    # A product can move to another owner, who hasn't answered anything yet.
    def requests_for(product)
      AffiliateRequest.where(requester: seller, seller: product.user, product:)
    end

    def ineligible_reason(found)
      return "We couldn't find a product at this URL. Paste the link to its Gumroad product page." if found.nil? || !found.published? || found.banned? || found.archived? || !found.user&.account_active?
      return "This is your own product. Choose it from the list instead." if found.user_id == seller.id
      # Someone else's collaboration is fine: checkout credits the affiliate and the collaborator.
      return "You can't offer this product because you already earn a share of it as a collaborator." if seller.collaborator_for?(found)
      return "Calls cannot be offered as upsells." if found.native_type == Link::NATIVE_TYPE_CALL
      return "You can't offer this product because it isn't sold on its own. Paste the link to another product." if found.sold_only_as_add_on?
      return "This seller can't have affiliates. Paste the link to another seller's product." if found.user.has_brazilian_stripe_connect_account?
      return "You can't offer other sellers' products because you're using a Brazilian Stripe account. Choose one of your own products instead." if seller.has_brazilian_stripe_connect_account?

      return if seller.products_to_cross_sell_as_affiliate.exists?(found.id)
      # The owner reads the request beside the seller's email address.
      return "You have to confirm your email address before you can do that." unless seller.confirmed?
      return "#{found.user.display_name} doesn't accept affiliate requests. Paste the link to another seller's product." if found.user.disable_affiliate_requests?

      "#{found.user.display_name} declined your request for this product. Paste the link to another product." if requests_for(found).last&.ignored?
    end

    def daily_limit_reached?
      AffiliateRequest.where(requester: seller, created_at: 1.day.ago..).count >= DAILY_REQUEST_LIMIT
    end

    def confirmed_rate?(basis_points)
      percentage = BigDecimal(commission_percentage.to_s, exception: false)
      percentage && percentage * 100 == basis_points
    end

    def requested_basis_points
      percentage = Integer(commission_percentage.to_s, 10, exception: false)
      return if percentage.nil?

      basis_points = percentage * 100
      basis_points if basis_points.between?(Affiliate::BasisPointsValidations::MIN_AFFILIATE_BASIS_POINTS, Affiliate::BasisPointsValidations::MAX_AFFILIATE_BASIS_POINTS)
    end

    def commission_error
      "Enter a commission between #{Affiliate::BasisPointsValidations::MIN_AFFILIATE_BASIS_POINTS / 100}% and #{Affiliate::BasisPointsValidations::MAX_AFFILIATE_BASIS_POINTS / 100}%."
    end
end
