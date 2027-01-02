# frozen_string_literal: true

class PublicController < ApplicationController
  include ActionView::Helpers::NumberHelper
  include MarkdownTwin

  # Written by app/javascript/pages/Public/markdownDocs.test.tsx from the React pages.
  MARKDOWN_DOCS = Rails.root.join("app/views/public/markdown")

  before_action { opt_out_of_header(:csp) } # for the use of external JS on public pages

  before_action :set_on_public_page
  before_action :prefer_markdown, only: [:api, :ping]

  layout "inertia", only: [:widgets, :ping, :api, :charge, :license_key_lookup]

  def home
    redirect_to(user_signed_in? ? after_sign_in_path_for(logged_in_user) : login_path, allow_other_host: true)
  end

  def widgets
    set_meta_tag(title: "Widgets")
    widget_presenter = WidgetPresenter.new(seller: current_seller)

    render inertia: "Public/Widgets", props: widget_presenter.widget_props
  end

  def charge
    set_meta_tag(title: "Why is there a charge on my account?")
    render inertia: "Public/Charge"
  end

  def charge_data
    last_4 = params[:last_4]
    # A non-scalar last_4 is not a card suffix and must not reach `length`; matching nothing keeps
    # a malformed request from widening to every purchase on the email.
    return render json: { success: false } if last_4.present? && !last_4.is_a?(String)

    purchases = Purchase.successful_gift_or_nongift.where("email = ?", scalar_param(:email))
    purchases = purchases.where("card_visual like ?", "%#{last_4}%") if last_4.present? && last_4.length == 4
    purchases = scope_by_year_and_month(purchases, params[:year], params[:month])
    if purchases.none?
      render json: { success: false }
    else
      CustomerMailer.grouped_receipt(purchases.ids).deliver_later(queue: "critical")
      render json: { success: true }
    end
  end

  def license_key_lookup_data
    all_purchases = Purchase.successful_gift_or_nongift.where("email = ?", scalar_param(:email))
    all_purchases = scope_by_year_and_month(all_purchases, params[:year], params[:month])
    purchases = all_purchases
    recommendations = true
    product_query = scalar_param(:product_query)
    if product_query.present?
      query = extract_permalink_from_query(product_query.strip)
      scoped = all_purchases.joins(:link).where(
        "links.name LIKE ? OR links.unique_permalink = ? OR links.custom_permalink = ?",
        "%#{Purchase.sanitize_sql_like(query)}%", query, query
      )
      # Fall back to the full set rather than reporting `false` on no match: an unauthenticated
      # caller who already knows the email must not learn whether it purchased ANY specific
      # product from the response alone.
      if scoped.exists?
        purchases = scoped
        recommendations = false
      end
    end
    if purchases.none?
      render json: { success: false }
    else
      CustomerMailer.grouped_receipt(purchases.ids, recommendations:).deliver_later(queue: "critical")
      render json: { success: true }
    end
  end

  def paypal_charge_data
    return render json: { success: false } if params[:invoice_id].nil?

    invoice_id = params[:invoice_id].to_s
    if invoice_id.start_with?(Charge::COMBINED_CHARGE_PREFIX)
      charge = Charge.find_by_external_id(invoice_id.delete_prefix(Charge::COMBINED_CHARGE_PREFIX))
      purchases = charge ? charge.successful_purchases.to_a : []
      return render json: { success: false } if purchases.empty?

      # The charge receipt is already marked sent, so resend each purchase's own receipt.
      purchases.each { |purchase| SendPurchaseReceiptJob.perform_async(purchase.id, true) }
    else
      purchase = Purchase.find_by_external_id(invoice_id)
      return render json: { success: false } if purchase.nil?

      SendPurchaseReceiptJob.perform_async(purchase.id)
    end
    render json: { success: true }
  end

  def license_key_lookup
    set_meta_tag(title: "Find your download or license key")
    render inertia: "Public/LicenseKeyLookup"
  end

  # api methods

  def api
    markdown = MARKDOWN_DOCS.join("api.md").read
    return render_markdown(markdown, canonical_url: api_url) if request.format.md?

    set_meta_tag(title: "API")
    set_markdown_twin(markdown, url: api_url(format: :md))
    render inertia: "Public/Api", props: { license_device_limit_enabled: Feature.active?(:license_device_limit) }
  end

  def api_resource
    doc = MARKDOWN_DOCS.join("api", "#{params[:resource]}.md")
    return e404 unless doc.file?

    render_markdown(doc.read, canonical_url: api_url)
  end

  def ping
    markdown = MARKDOWN_DOCS.join("ping.md").read
    return render_markdown(markdown, canonical_url: ping_url) if request.format.md?

    set_meta_tag(title: "Ping")
    set_markdown_twin(markdown, url: ping_url(format: :md))
    render inertia: "Public/Ping"
  end

  def working_webhook
    render plain: "http://www.gumroad.com"
  end

  def crossdomain
    respond_to :xml
  end

  private
    def set_on_public_page
      @body_class = "public"
    end

    # An array-shaped param (`?email[]=a`) arrives as a list: as a bind value it produces
    # `email = 'a','b'` and MySQL rejects it (1241), and Array#strip raises. These public
    # lookups are only ever sent scalars, so anything else reads as absent.
    def scalar_param(key)
      value = params[key]
      value.is_a?(String) ? value : nil
    end

    # A buyer may paste the product's URL (any /l/:permalink form, with or without host)
    # rather than typing its name — take the last non-empty path segment as the permalink
    # candidate and fall through to the LIKE/permalink match unchanged if it doesn't parse.
    def extract_permalink_from_query(query)
      return query unless query.match?(%r{\Ahttps?://}i) || query.include?("/")

      path = URI.parse(query).path rescue query
      path.split("/").reverse.find(&:present?) || query
    end

    # Month is only applied when year is also present — the frontend disables the month
    # picker until a year is chosen, but an unauthenticated GET can still send month alone.
    EARLIEST_PURCHASE_YEAR = 2011

    def scope_by_year_and_month(purchases, year, month)
      # to_s first: `?year[]=2024` yields an Array, and Array#to_i would 500.
      year_i = year.to_s.to_i
      return purchases if year_i < EARLIEST_PURCHASE_YEAR || year_i > Time.current.year

      month_i = month.to_s.to_i
      if (1..12).cover?(month_i)
        range_start = Time.utc(year_i, month_i)
        purchases.where(created_at: range_start...range_start.next_month)
      else
        range_start = Time.utc(year_i)
        purchases.where(created_at: range_start...range_start.next_year)
      end
    end
end
