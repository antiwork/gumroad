# frozen_string_literal: true

class FollowersController < ApplicationController
  layout "inertia"
  include CustomDomainConfig
  include Pagy::Backend
  include PageMeta::Post
  include ValidateRecaptcha
  include OptOutRetry
  include MobileAppWebView

  enable_mobile_app_web_view only: :index

  PUBLIC_ACTIONS = %i[new create from_embed_form confirm cancel].freeze
  before_action :authenticate_user!, except: PUBLIC_ACTIONS
  after_action :verify_authorized, except: PUBLIC_ACTIONS

  before_action :fetch_follower, only: %i[confirm cancel destroy]
  before_action :set_user_and_custom_domain_config, only: :new

  FOLLOWERS_PER_PAGE = 20

  def index
    authorize [:audience, Follower]

    # Load more and search are partial reloads of a page the seller already viewed.
    create_user_event("followers_view") unless request.inertia_partial?

    set_meta_tag(title: "Subscribers")
    set_meta_tag(property: "og:title", content: "Posts")

    email = string_param(:email).strip

    all_followers = current_seller.followers.active.order(confirmed_at: :desc, id: :desc)
    searched_followers = all_followers
    searched_followers = searched_followers.where("email LIKE ?", "%#{email}%") if email.present?

    pagination, paginated_followers = pagy_countless(
      searched_followers,
      page: [string_param(:page).to_i, 1].max,
      limit: FOLLOWERS_PER_PAGE,
      # Countless accepts only :empty_page here (no :last_page), and a stale or hand-edited page
      # link must not 500.
      overflow: :empty_page
    )

    render inertia: "Followers/Index", props: {
      followers: InertiaRails.merge { paginated_followers.as_json(pundit_user:) },
      total_count: -> { all_followers.count },
      page: pagination.page,
      has_more: pagination.next.present?,
      email:,
    }
  end

  def create
    if follow_needs_captcha?(followed_user_from_params)
      message = ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE
      respond_to do |format|
        format.html { redirect_to custom_domain_subscribe_path, alert: message, status: :see_other }
        format.json { render json: { success: false, message: }, status: :unprocessable_entity }
      end
      return
    end

    follower = create_follower(params)

    respond_to do |format|
      format.html do
        return redirect_to custom_domain_subscribe_path, alert: "Sorry, something went wrong." if follower.nil?
        return redirect_to custom_domain_subscribe_path, alert: follower.errors.full_messages.to_sentence if follower.errors.present?

        redirect_to custom_domain_subscribe_path, notice: follow_confirmation_message(follower), status: :see_other
      end
      format.json do
        if follower.nil?
          render json: { success: false, message: "Sorry, something went wrong." }, status: :unprocessable_entity
          return
        end
        if follower.errors.present?
          render json: { success: false, message: follower.errors.full_messages.to_sentence }, status: :unprocessable_entity
          return
        end

        render json: { success: true, message: follow_confirmation_message(follower) }
      end
    end
  end

  def new
    redirect_to @user.profile_url, allow_other_host: true
  end

  # JSON serves the gumroad:follow bridge on custom HTML pages, where the
  # trusted wrapper fetches this endpoint and relays the outcome into the
  # sandboxed page — a redirect would be invisible there. Every other format
  # keeps the pre-existing render/redirect behavior (a plain `if` rather than
  # respond_to, so formats that never had an explicit branch don't start
  # raising UnknownFormat). Both formats 404 on the same predicate: a seller
  # that doesn't resolve to a public profile.
  def from_embed_form
    followed_user = followed_user_from_params
    if FollowRecaptcha.required?(followed_user)
      # The embed form is copy-pasted HTML living on someone else's website, so
      # there is no CAPTCHA there for the visitor to solve — which is also why
      # this endpoint is the one an abuser would script. For a seller we haven't
      # reviewed, refuse the follow outright and point the visitor at the
      # seller's own subscribe page, which does render a challenge, so a real
      # person can still finish subscribing in one more click.
      subscribe_url = custom_domain_subscribe_url(host: followed_user.subdomain_with_protocol) if followed_user.subdomain.present?
      # name_or_username is never blank: User#username falls back to the account's
      # external id when the column is empty, so a seller with no name and no
      # claimed profile URL still names themselves by id here.
      message = "Please subscribe from #{followed_user.name_or_username}'s subscribe page so we can confirm you're not a bot."
      waitlist_product = waitlist_product_from_params(followed_user)
      if waitlist_product
        # The native waitlist page runs the challenge; the custom page cannot.
        native_url = waitlist_product.long_url
        waitlist_url = "#{native_url}#{native_url.include?("?") ? "&" : "?"}native=true"
        message = "Please join the waitlist from the product page so we can confirm you're not a bot."
      end
      # The JSON callers render the message as plain text with no link element:
      # the custom-HTML follow bridge relays it into a sandboxed page that can't
      # be handed markup. Put the destination in the sentence for them, or the
      # visitor is told to go somewhere without being told where.
      if request.format.json?
        destination = waitlist_url || subscribe_url
        message = "#{message} #{destination}" if destination.present?
        return render json: { success: false, message: }, status: :unprocessable_entity
      end

      return render inertia: "Followers/FromEmbedForm", props: { success: false, message:, subscribe_url:, waitlist_url: }
    end

    @follower = create_follower(params, source: Follower::From::EMBED_FORM)

    if @follower.nil? || @follower.errors.present?
      message = @follower&.errors&.full_messages&.to_sentence || "Something went wrong. Please try to follow the creator again."
      user = followed_user
      if request.format.json?
        return e404_json unless user.try(:username)
        return render json: { success: false, message: }, status: :unprocessable_entity
      end
      flash[:warning] = message
      e404 unless user.try(:username)
      return redirect_to user.profile_url, allow_other_host: true
    end

    message = follow_confirmation_message(@follower)
    return render json: { success: true, message: } if request.format.json?
    render inertia: "Followers/FromEmbedForm", props: { success: true, message:, confirmed: @follower.confirmed? }
  end

  def confirm
    e404 unless @follower.user.account_active?
    if @follower.newsletter_retired?
      return redirect_to @follower.user.profile_url, alert: Follower::RETIRED_NEWSLETTER_MESSAGE, allow_other_host: true
    end

    @follower.confirm!

    destination = @follower.user.follow_redirect_destination
    # No notice here: it would stay in the session and show on the next Gumroad page they open.
    return redirect_to destination, allow_other_host: true if destination.present?

    redirect_to @follower.user.profile_url, notice: "Thanks for the follow!", allow_other_host: true
  rescue ActiveRecord::RecordInvalid
    # The newsletter can retire while this confirmation waits on its cutover row.
    raise unless @follower.errors.added?(:base, Follower::RETIRED_NEWSLETTER_MESSAGE)

    redirect_to @follower.user.profile_url, alert: Follower::RETIRED_NEWSLETTER_MESSAGE, allow_other_host: true
  end

  def destroy
    authorize [:audience, @follower]

    Follower.with_opt_out_lock_wait { @follower.mark_deleted! }

    redirect_to followers_path, notice: "Follower removed!", status: :see_other
  rescue ActiveRecord::LockWaitTimeout
    retry_opt_out_later
  end

  def cancel
    follower_id = @follower.external_id
    Follower.with_opt_out_lock_wait { @follower.mark_deleted! }
    respond_to do |format|
      format.html { render inertia: "Followers/Cancel" }
      format.json do
        render json: {
          success: true,
          follower_id:
        }
      end
    end
  rescue ActiveRecord::LockWaitTimeout
    retry_opt_out_later(retry_page: true)
  end

  private
    # A page number is a scalar in the URLs the page builds. An array- or hash-shaped param is not
    # one to honour, and reaches Integer-only code if passed on.
    def string_param(name)
      value = params[name]
      value.is_a?(String) ? value : ""
    end

    # A request param read as a plain String, or nil. A forged nested param
    # (`seller_id[$eq]=x`, or a JSON object) parses to ActionController::Parameters
    # or an Array, and handing that to ActiveRecord's find_by reaches the query
    # builder and raises TypeError: can't quote ActionController::Parameters (500).
    # Anything that is not a String reads as absent, the same as an omitted param.
    def scalar_string_param(name)
      value = params[name]
      value if value.is_a?(String)
    end

    # True when this follow submission had to pass a CAPTCHA and didn't.
    #
    # Both public entry points check it, because a challenge on only one of them
    # is no challenge at all: the two endpoints take the same parameters, so
    # anyone scripting /follow would simply script /follow_from_embed_form
    # instead.
    def follow_needs_captcha?(followed_user)
      return false unless FollowRecaptcha.required?(followed_user)

      # Hostname-verifying variant, same as checkout. A site key is public, so
      # without it a token minted on a page the attacker controls verifies fine
      # here — which is the token-farming lane this gate exists to close. The
      # allowlist (`hostname_allowed?`) already covers every host a follow form
      # legitimately renders on: gumroad.com, seller subdomains, and registered
      # custom domains.
      !valid_recaptcha_response_and_hostname?(site_key: FollowRecaptcha.site_key, surface: FollowRecaptcha::SURFACE)
    end

    def followed_user_from_params
      return @followed_user_from_params if defined?(@followed_user_from_params)

      seller_id = scalar_string_param(:seller_id)
      # Blank seller_id must not reach the lookup: `User.find_by_external_id` is the
      # dynamic finder on the external_id column, so a nil would match a user with a
      # null external_id instead of reading as an unknown seller.
      @followed_user_from_params = seller_id.present? ? User.find_by_external_id(seller_id) : nil
    end

    # One home for the visitor-facing outcome copy, shared by #create and
    # #from_embed_form so the subscribe page, the third-party embed form, and
    # the custom-page follow bridge can never drift apart.
    def follow_confirmation_message(follower)
      if @waitlist_product
        return follower.confirmed? ?
          "You're on the list. #{follower.user.name_or_username} will email you when it launches." :
          "You're on the list for #{follower.user.name_or_username}'s launch. Check your inbox to confirm."
      end

      follower.confirmed? ?
        "You are now following #{follower.user.name_or_username}!" :
        "Check your inbox to confirm your follow request to #{follower.user.name_or_username}."
    end

    # Reuses the memoized lookup rather than re-querying: both actions have
    # already resolved the seller to decide whether a CAPTCHA was needed.
    def create_follower(params, source: nil)
      # Treat a suspended or deleted seller exactly like an unknown one. Creating
      # a follow makes Gumroad email a "Please confirm your follow request"
      # message to whatever address was posted here — and this is a public,
      # unauthenticated endpoint, so for a banned seller that turns our own
      # sending domain into a relay for mail they can no longer legitimately
      # trigger (a phishing ring abused exactly this after its accounts were
      # suspended). Follower::CreateService applies the same `account_active?`
      # check; it is duplicated here so the request is rejected at the first
      # entry point and so callers can't reach the service for an inactive
      # seller at all. Falling through to the nil path (rather than a dedicated
      # error) keeps the response identical to an unknown seller_id, so the
      # endpoint doesn't disclose whether an account is suspended.
      followed_user = followed_user_from_params
      return if followed_user.nil? || !followed_user.account_active?

      follower_email = scalar_string_param(:email)
      follower_user_id = follower_email.present? ? User.find_by(email: follower_email)&.id : nil

      followed_user.add_follower(
        follower_email,
        follower_user_id:,
        logged_in_user:,
        source:,
        waitlist_product: waitlist_product_from_params(followed_user)
      )
    end

    # The product a visitor joined the waitlist from, resolved among the followed seller's own
    # products so a posted id can never attach a follow to someone else's product. Only a product
    # whose page shows the waitlist takes entries; any other id is ignored, and the follow itself is
    # still valid.
    def waitlist_product_from_params(followed_user)
      product_id = scalar_string_param(:product_id)
      return if product_id.blank?

      product = followed_user.products.find_by_external_id(product_id)
      @waitlist_product = product if product&.accepts_waitlist_signups?
    end

    def fetch_follower
      @follower = Follower.find_by_external_id(scalar_string_param(:id))
      return if @follower

      respond_to do |format|
        format.html { e404 }
        format.json { e404_json }
      end
    end
end
