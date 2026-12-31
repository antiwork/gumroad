# frozen_string_literal: true

class UrlRedirectsController < ApplicationController
  include SignedUrlHelper
  include ProductsHelper
  include PageMeta::Favicon

  # Page ids are rich content external ids (24 characters). The buyer sends this value and it is
  # stored in purchases.json_data, so reject an oversized one here before JsonData's length guard raises.
  MAX_CONTENT_PAGE_ID_LENGTH = 64

  layout "inertia", only: [:expired, :rental_expired_page, :membership_inactive_page, :confirm_page, :read, :stream, :download_page, :play]

  before_action :fetch_url_redirect, except: %i[
    show stream download_subtitle_file subtitle_file_vtt read download_archive download_product_files
  ]
  before_action :redirect_bundle_purchase_to_library_if_needed, only: :download_page
  before_action :redirect_to_coffee_page_if_needed, only: :download_page
  before_action :check_permissions, only: %i[show stream download_page
                                             hls_playlist download_subtitle_file subtitle_file_vtt read
                                             download_archive download_product_files
                                             save_last_content_page play cast_source]
  before_action :require_product_build_player, only: :play
  before_action :hide_layouts, only: %i[
    show download_product_files smil hls_playlist download_subtitle_file subtitle_file_vtt
  ]
  # media_urls and smil are fetched by the player with the page's own cookies, so they skip the
  # purchaser and email-confirmation gates in check_permissions. They must still honour the ways
  # access ends, or a token kept after a refund keeps streaming (and smil keeps logging watches).
  before_action :require_access_not_ended, only: %i[media_urls smil]
  # smil does not run check_permissions, so this must precede the rental stamp.
  # Otherwise a leaked token starts the viewing window and the request still 404s.
  before_action :require_seller_for_test_purchase, only: %i[media_urls smil change_purchaser]
  before_action :mark_rental_as_viewed, only: %i[smil hls_playlist]
  after_action :register_that_user_has_downloaded_product, only: %i[download_page show stream read play]
  after_action -> { create_consumption_event!(ConsumptionEvent::EVENT_TYPE_READ) }, only: [:read]
  after_action -> { create_consumption_event!(ConsumptionEvent::EVENT_TYPE_WATCH) }, only: [:hls_playlist, :smil]
  after_action -> { create_consumption_event!(ConsumptionEvent::EVENT_TYPE_DOWNLOAD) }, only: [:show]
  after_action -> { create_download_page_view_consumption_event! }, only: [:download_page]

  skip_before_action :check_suspended, only: %i[confirm]
  before_action :set_noindex_header, only: %i[confirm_page download_page]

  rescue_from ActionController::RoutingError do |exception|
    if params[:action] == "read"
      redirect_to user_signed_in? ? library_path : root_path
    else
      raise exception
    end
  end

  module AddToLibraryOption
    NONE = "none"
    ADD_TO_LIBRARY_BUTTON = "add_to_library_button"
    SIGNUP_FORM = "signup_form"
  end

  def show
    location = @url_redirect.redirect_or_s3_location
    trigger_files_lifecycle_events
    redirect_to location, allow_other_host: true
  rescue Aws::S3::Errors::NotFound
    @file_download_failed = true
    flash[:warning] = "The file is no longer available. Please contact the seller."
    redirect_to @url_redirect.download_page_url, allow_other_host: true
  end

  def read
    product = @url_redirect.referenced_link
    @product_file = @url_redirect.product_file(params[:product_file_id])
    @product_file = product.product_files.alive.find(&:browser_readable?) if product.present? && @product_file.nil?
    e404 unless @product_file&.browser_readable?

    s3_retrievable = @product_file
    if @product_file.must_be_pdf_stamped?
      stamped = @url_redirect.alive_stamped_pdfs.find_by(product_file_id: @product_file.id)
      if stamped.nil?
        enqueue_stamp_and_notify_buyer!
        flash[:warning] = "We are preparing the file for download. You will receive an email when it is ready."
        return redirect_to(@url_redirect.download_page_url, allow_other_host: true)
      end
      s3_retrievable = stamped
    end
    title = @product_file.with_product_files_owner.name
    set_meta_tag(title:)
    read_url = signed_download_url_for_s3_key_and_filename(s3_retrievable.s3_key, s3_retrievable.s3_filename, cache_group: "read")

    if @product_file.epub?
      asset_sources = [Rails.application.config.asset_host].compact_blank
      override_content_security_policy_directives(
        child_src: ["'self'", "data:", "blob:"],
        font_src: ["'self'", "data:", "blob:", *asset_sources],
        frame_src: ["'self'", "data:", "blob:"],
        img_src: ["'self'", "data:", "blob:"],
        media_src: ["'self'", "data:", "blob:"],
        object_src: ["'self'", "data:", "blob:"],
        style_src: ["'self'", "'unsafe-inline'", "blob:", *asset_sources]
      )
    end

    trigger_files_lifecycle_events

    render inertia: "UrlRedirects/Read", props: UrlRedirectPresenter.new(url_redirect: @url_redirect, logged_in_user:).read_page_props(
      product_file: @product_file,
      read_url:,
      title:,
    )
  rescue ArgumentError
    redirect_to(library_path)
  end

  def download_page
    if download_page_polling_request?
      props = requested_download_page_polling_props
      return render(inertia: "UrlRedirects/DownloadPage", props:)
    end

    set_download_page_meta_tags
    trigger_files_lifecycle_events

    presenter = UrlRedirectPresenter.new(url_redirect: @url_redirect, logged_in_user:)
    props = presenter.download_page_with_content_props(common_props).merge(
      audio_durations: InertiaRails.optional { audio_durations_data },
      latest_media_locations: InertiaRails.optional { latest_media_locations_data },
      dropbox_api_key: DROPBOX_PICKER_API_KEY,
    )

    render inertia: "UrlRedirects/DownloadPage", props:
  end

  def download_product_files
    external_links = []
    if params[:all_post_files] == "true"
      e404 unless request.format.json? && @url_redirect.with_product_files.is_a?(Installment)
      # Dropbox can fetch a post's public links directly. Only sign files that pass the download check.
      external_links, product_files = @url_redirect.alive_product_files.reject(&:stream_only?).partition(&:external_link?)
    else
      product_files = @url_redirect.alive_product_files.by_external_ids(params[:product_file_ids])
    end
    e404 if product_files.blank? && external_links.empty?
    e404 unless product_files.all? { @url_redirect.is_file_downloadable?(_1) }

    if product_files.any? { _1.must_be_pdf_stamped? && @url_redirect.missing_stamped_pdf?(_1) }
      enqueue_stamp_and_notify_buyer!
      message = "We are preparing the file for download. You will receive an email when it is ready."
      if request.format.json?
        return render(json: { error: message }, status: :unprocessable_entity)
      else
        flash[:warning] = message
        return redirect_to(@url_redirect.download_page_url, allow_other_host: true)
      end
    end

    if request.format.json?
      files = product_files.map { { url: @url_redirect.signed_location_for_file(_1), filename: _1.filename_with_extension } }
      files.concat(external_links.map { { url: _1.url, filename: nil } })
      render json: { files: }
    else
      # Non-JSON requests to this controller route pass an array with a single product file ID for `product_file_ids`
      @product_file = product_files.first
      redirect_to(@url_redirect.signed_location_for_file(@product_file), allow_other_host: true)
      create_consumption_event!(ConsumptionEvent::EVENT_TYPE_DOWNLOAD)
    end
  rescue Aws::S3::Errors::NotFound
    if request.format.json?
      render(json: { error: "The file is no longer available." }, status: :not_found)
    else
      flash[:warning] = "The file is no longer available. Please contact the seller."
      redirect_to(@url_redirect.download_page_url, allow_other_host: true)
    end
  end

  def download_archive
    folder_id = params[:folder_id].presence
    return download_bundle_archive if !folder_id && @url_redirect.purchase&.is_bundle_purchase?

    if folder_id
      archive, status = @url_redirect.request_folder_archive(folder_id)
    elsif @url_redirect.with_product_files.is_a?(Installment)
      archive, status = @url_redirect.request_post_archive
    else
      archive = @url_redirect.entity_archive
    end

    if request.format.json?
      url = url_redirect_download_archive_url(params[:id], folder_id:) if archive.present?
      status[:filename] = archive.download_filename if status && archive
      render json: { url:, **status.to_h }
    else
      if archive.nil?
        e404 unless status&.fetch(:status) == "preparing"

        flash[:warning] = ProductFilesArchive::PREPARING_DOWNLOAD_MESSAGE
        return redirect_to(@url_redirect.download_page_url, allow_other_host: true)
      end

      event_type = folder_id ? ConsumptionEvent::EVENT_TYPE_FOLDER_DOWNLOAD : ConsumptionEvent::EVENT_TYPE_DOWNLOAD_ALL
      redirect_to_archive(archive, event_type)
    end
  end

  def download_subtitle_file
    (product_file = @url_redirect.product_file(params[:product_file_id])) || e404
    e404 unless @url_redirect.is_file_downloadable?(product_file)
    (subtitle_file = product_file.subtitle_files.alive.find_by_external_id(params[:subtitle_file_id])) || e404
    # A subtitle row that points outside storage has no key to sign; answer 404 like a missing object.
    e404 if subtitle_file.s3_key.blank?

    redirect_to @url_redirect.signed_video_url(subtitle_file), allow_other_host: true
  rescue Aws::S3::Errors::NotFound
    # The stored subtitle file is gone from S3 — a 404, as subtitle_file_vtt below already returns
    # for the same row, instead of a 500.
    e404
  end

  # Serves a subtitle file to the video player as WebVTT with explicit cue
  # positioning, converting from the seller's stored file (usually .srt) on the
  # fly. The player can't be given the raw stored file: on iOS, Safari always
  # renders side-loaded captions with WebKit's native renderer, and WebKit
  # places cues that carry no explicit position settings at the right edge of
  # the video instead of centered at the bottom. Serving VTT with
  # "align:center position:50%" on every cue is the only fix that works
  # regardless of the player's renderer.
  # Serve-time conversion also covers every already-uploaded seller file with no
  # backfill. See https://github.com/antiwork/gumroad/issues/6043
  def subtitle_file_vtt
    (product_file = @url_redirect.product_file(params[:product_file_id])) || e404
    (subtitle_file = product_file.subtitle_files.alive.find_by_external_id(params[:subtitle_file_id])) || e404

    # The converted output only changes when the stored file changes, and a
    # SubtitleFile's S3 object is never overwritten in place (re-uploads create
    # new records/keys), so cache on the record itself. Every buyer streaming
    # the same video shares one S3 fetch + conversion.
    # A subtitle row that points outside storage has no object to read; answer 404 like a missing file.
    s3_object = subtitle_file.s3_object
    e404 if s3_object.nil?

    vtt = Rails.cache.fetch("subtitle_file_vtt/#{subtitle_file.cache_key_with_version}", expires_in: 1.day) do
      SubtitleToVttService.new(s3_object.get.body.read).perform
    end

    expires_in 1.hour, public: false
    render plain: vtt, content_type: "text/vtt"
  rescue Aws::S3::Errors::ServiceError
    # The stored file went missing or S3 hiccuped — the player treats a 404 as
    # "no captions" instead of surfacing an error to the buyer.
    e404
  end

  def smil
    @product_file = @url_redirect.product_file(params[:product_file_id])
    e404 if @product_file.blank?

    render plain: @url_redirect.smil_xml_for_product_file(@product_file), content_type: Mime[:text]
  end

  # Public: Returns a modified version of the transcoder-generated master playlist in order to prevent hotlinking.
  #
  # The original master playlist simply has relative paths to the resolution-specific playlists and works by the assumption that all playlist
  # files and .ts segments are public. This makes it easy for anyone to hotlink the video by posting the path to either of the playlist files.
  # The ideal way to prevent that is to use AES encryption. We instead make the playlist files private
  # and provide signed urls to these playlist files.
  def hls_playlist
    (@product_file = @url_redirect.product_file(params[:product_file_id]) || @url_redirect.alive_product_files.first) || e404
    hls_playlist_data = @product_file.hls_playlist
    e404 if hls_playlist_data.blank?
    render plain: hls_playlist_data, content_type: "application/x-mpegurl"
  end

  def confirm_page
    @content_unavailability_reason_code = UrlRedirectPresenter::CONTENT_UNAVAILABILITY_REASON_CODES[:email_confirmation_required]
    set_meta_tag(title: content_page_title("Confirm email"))
    extra_props = common_props.merge(
      confirmation_info: {
        id: @url_redirect.token,
        destination: params[:destination].presence || (@url_redirect.rich_content_json.present? ? "download_page" : nil),
        display: params[:display],
        email: params[:email],
        is_gift: @url_redirect.purchase&.is_gift_receiver_purchase? || false,
      },
    )
    props = UrlRedirectPresenter.new(url_redirect: @url_redirect, logged_in_user:).download_page_without_content_props(extra_props)

    render inertia: "UrlRedirects/ConfirmPage", props: props
  end

  def expired
    set_meta_tag(title: content_page_title("Access expired"))
    render inertia: "UrlRedirects/Expired", props: unavailable_page_props(:access_expired)
  end

  def rental_expired_page
    set_meta_tag(title: content_page_title("Your rental has expired"))
    render inertia: "UrlRedirects/RentalExpired", props: unavailable_page_props(:rental_expired)
  end

  def membership_inactive_page
    set_meta_tag(title: content_page_title("Your membership is inactive"))
    render inertia: "UrlRedirects/MembershipInactive", props: unavailable_page_props(:inactive_membership)
  end

  def change_purchaser
    if params[:email].blank? || !ActiveSupport::SecurityUtils.secure_compare(params[:email].strip.downcase, @url_redirect.purchase.email.strip.downcase)
      flash[:alert] = "Please enter the correct email address used to purchase this product"
      return redirect_to url_redirect_check_purchaser_path({ id: @url_redirect.token, next: params[:next].presence }.compact)
    end

    purchase = @url_redirect.purchase

    # A reassignment-locked purchase is frozen by our support team while its
    # ownership is being reviewed, so knowing the purchase email is not enough
    # to move it into another account.
    if purchase.is_reassignment_locked?
      flash[:alert] = "This purchase is under review and cannot be moved to another account. Please contact support for help."
      return redirect_to url_redirect_check_purchaser_path({ id: @url_redirect.token, next: params[:next].presence }.compact)
    end

    # A signed-out claim would persist a nil purchaser, silently removing the purchase from its
    # current owner's library. Pin login to the app domain: /login is not routed on seller
    # subdomains or custom domains (same reason library_url uses host: DOMAIN above).
    return redirect_to login_url(
      next: url_redirect_check_purchaser_path({ id: @url_redirect.token, next: params[:next].presence }.compact),
      host: DOMAIN,
      protocol: PROTOCOL
    ), allow_other_host: true if logged_in_user.nil?

    if purchase.claim_by_seller?(logged_in_user)
      flash[:alert] = "This is your customer's purchase, so it can't be moved into your account."
      return redirect_to url_redirect_check_purchaser_path({ id: @url_redirect.token, next: params[:next].presence }.compact)
    end

    if purchase.transferred_to_another_user?(logged_in_user)
      flash[:alert] = TransferredPurchaseAccess::TRANSFERRED_PURCHASE_ALERT
      return redirect_to url_redirect_check_purchaser_path({ id: @url_redirect.token, next: params[:next].presence }.compact)
    end

    # A purchaser-only claim must not re-run charge validation: `financial_transaction_validation`
    # is registered on the `:successful` state and would reject a success row whose charge fields
    # are incomplete (older/migrated or imported purchases), turning the claim into a 500. Save with
    # `validate: false` so the write still runs the same callbacks and touches `updated_at` as before,
    # skipping only the validators.
    purchase.purchaser = logged_in_user
    purchase.save!(validate: false)
    redirect_to_next
  end

  def confirm
    forwardable_query_params = {}
    forwardable_query_params[:display] = params[:display] if params[:display].present?
    if @url_redirect.purchase&.is_test_purchase? && !test_purchase_viewer?
      return redirect_to_app_login(confirm_page_path(id: @url_redirect.token, destination: params[:destination], **forwardable_query_params))
    end

    if @url_redirect.purchase.email.casecmp(params[:email].to_s.strip.downcase).zero?
      set_confirmed_redirect_cookie
      if params[:destination] == "download_page"
        redirect_to url_redirect_download_page_path(@url_redirect.token, **forwardable_query_params)
      elsif params[:destination] == "stream"
        redirect_to url_redirect_stream_page_path(@url_redirect.token, **forwardable_query_params)
      elsif params[:destination] == "play"
        redirect_to url_redirect_play_path(@url_redirect.token, **forwardable_query_params)
      else
        redirect_to url_redirect_path(@url_redirect.token, **forwardable_query_params)
      end
    else
      flash[:alert] = "Wrong email. Please try again."
      redirect_to confirm_page_path(id: @url_redirect.token, **forwardable_query_params)
    end
  end

  def send_to_kindle
    return render json: { success: false, error: "Please enter a valid Kindle email address" } if params[:email].blank?

    purchase = @url_redirect.purchase
    if purchase && (purchase.stripe_refunded || (purchase.chargeback_date.present? && !purchase.chargeback_reversed) || purchase.is_access_revoked)
      return e404_json
    end
    return e404_json if @url_redirect.rental_expired?
    return e404_json if purchase&.is_test_purchase? && !test_purchase_viewer?
    return e404_json if purchase && !purchase.subscription_grants_access?
    if purchase && user_signed_in? && purchase.purchaser.present? && logged_in_user != purchase.purchaser && !viewer_owns_subscription?(purchase) && !logged_in_user.is_team_member?
      return e404_json
    end
    return e404_json if !buyer_email_gate_cleared?(purchase)

    @product_file = @url_redirect.product_file(params[:file_external_id])
    return render json: { success: false, error: "File not found" }, status: :not_found if @product_file.nil?
    return render json: { success: false, error: "This file cannot be sent to Kindle" }, status: :unprocessable_entity if !@product_file.can_send_to_kindle? || @product_file.hide_kindle_and_read_buttons?

    # Don't email the original upload while the stamped copy is missing.
    if @product_file.must_be_pdf_stamped? && @url_redirect.missing_stamped_pdf?(@product_file)
      enqueue_stamp_and_notify_buyer!
      return render json: { success: false, error: "We are preparing the file. Please try again in a few minutes." }, status: :unprocessable_entity
    end

    if logged_in_user.present?
      logged_in_user.kindle_email = params[:email]
      return render json: { success: false, error: logged_in_user.errors.full_messages.to_sentence } unless logged_in_user.save
    end

    @product_file.send_to_kindle(params[:email], url_redirect: @url_redirect)
    create_consumption_event!(ConsumptionEvent::EVENT_TYPE_READ)
    render json: { success: true }
  rescue ArgumentError => e
    render json: { success: false, error: e.message }
  end

  # Consumption event is created by front-end code
  def stream
    set_meta_tag(title: "Watch")
    product_file = @url_redirect.product_file(params[:product_file_id]) || @url_redirect.alive_product_files.find(&:streamable?)
    e404 unless product_file&.streamable?

    render inertia: "UrlRedirects/Stream", props: UrlRedirectPresenter.new(url_redirect: @url_redirect, logged_in_user:).stream_page_props(product_file:)
  end

  # Where a cast device (Chromecast, AirPlay) plays one video from, asked for when the buyer starts
  # casting. See UrlRedirect#cast_source_for.
  def cast_source
    return e404_json unless @url_redirect.video_casting_enabled?

    product_file = @url_redirect.product_file(params[:product_file_id])
    return e404_json unless product_file&.streamable?

    source = @url_redirect.cast_source_for(product_file)
    return e404_json if source.nil?

    render json: source
  end

  def media_urls
    return render json: {} if params[:file_ids].blank?

    json = @url_redirect.alive_product_files.by_external_ids(params[:file_ids]).each_with_object({}) do |product_file, hash|
      urls = []
      urls << @url_redirect.hls_playlist_or_smil_xml_path(product_file) if product_file.streamable?
      urls << @url_redirect.signed_location_for_file(product_file) if product_file.listenable? || product_file.streamable?
      hash[product_file.external_id] = urls
    end

    render json:
  end

  def save_last_content_page
    return render json: { success: false, error: "Purchase not found" }, status: :unprocessable_entity if @url_redirect.purchase.blank?

    page_id = params[:page_id]
    valid_page_id = page_id.nil? || (page_id.is_a?(String) && page_id.length <= MAX_CONTENT_PAGE_ID_LENGTH)
    return render json: { success: false, error: "Invalid page" }, status: :unprocessable_entity unless valid_page_id

    @url_redirect.purchase.update!(last_content_page_id: page_id)
    render json: { success: true }
  end

  # The player page: the live build full-window, in a sandboxed frame, with the save bridge around it.
  # Access is checked here, with the buyer's cookies, and the frame then loads the build under a grant
  # (see ProductBuild#player_grant).
  def play
    product = @url_redirect.referenced_link
    build = product.product_builds.live.where.not(site_unpacked_at: nil).first
    return e404 if build.nil? || !build.free_play_allowed?(@url_redirect.purchase)

    # Playing starts a rental's viewing window, the same as streaming a video.
    @url_redirect.mark_rental_as_viewed!
    grant = build.player_grant(url_redirect_token: @url_redirect.token, purchase_id: @url_redirect.purchase_id)
    # A seller trying their own build (the purchase carries the seller's public email) is not a play:
    # no session starts, and the page sends no heartbeat.
    session = ProductBuildPlaySession.start!(product_build: build, purchase: @url_redirect.purchase) unless @url_redirect.purchase.is_test_purchase?
    set_meta_tag(title: product.name)

    render inertia: "UrlRedirects/Play", props: {
      title: product.name,
      is_mobile_app_web_view: params[:display] == "mobile_app",
      # The trailing slash makes the build's relative file paths resolve under the grant.
      frame_url: "#{request.path.chomp("/")}/#{grant}/",
      content_page_url: @url_redirect.download_page_url,
      heartbeat_url: session && play_heartbeat_endpoint(build, session),
      heartbeat_interval_ms: ProductBuildPlaySession::HEARTBEAT_INTERVAL.in_milliseconds,
    }
  end

  private
    # The player page's heartbeat, under a grant that names the play session its page load started.
    def play_heartbeat_endpoint(build, session)
      grant = build.player_heartbeat_grant(url_redirect_token: @url_redirect.token, purchase_id: @url_redirect.purchase_id, session_id: session.id)
      "#{request.path.chomp("/")}/#{grant}/heartbeat"
    end

    def enqueue_stamp_and_notify_buyer!
      PdfStampingService.enqueue_buyer_download_stamp!(@url_redirect.purchase_id)
    end

    def trigger_files_lifecycle_events
      @url_redirect.update_transcoded_videos_last_accessed_at
      @url_redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
      # Stamped PDFs expire (ExpireStampedPdfsJob), and a stream_only file shows no Download
      # button to restamp one on click, so recover on render the way videos do above.
      @url_redirect.enqueue_job_to_regenerate_deleted_stamped_pdfs
    end

    # A bundle ZIP is built when the buyer asks for it: the Library polls this as JSON, and the link in
    # its email lands here as HTML.
    def download_bundle_archive
      archive, status = @url_redirect.request_bundle_archive
      if request.format.json?
        if archive
          status = status.merge(filename: archive.download_filename)
          url = url_redirect_download_archive_url(params[:id])
        end
        return render json: { url:, **status }
      end
      return redirect_to_archive(archive, ConsumptionEvent::EVENT_TYPE_DOWNLOAD_ALL) if archive.present?

      bundle_name = @url_redirect.purchase.link.name
      if status[:status] == "failed"
        flash[:warning] = "We couldn't prepare a ZIP of #{bundle_name}. Please download its products one by one instead."
      elsif status[:email]
        flash[:notice] = "We're preparing a ZIP of #{bundle_name}. We'll email you a link when it's ready."
      else
        flash[:notice] = "We're preparing a ZIP of #{bundle_name}. Please try again in a minute."
      end
      # A guest checkout has no Library; its download page lists the bundle's products instead.
      destination = @url_redirect.purchase.purchaser_id.nil? ? @url_redirect.download_page_url : bundle_library_url
      redirect_to destination, allow_other_host: true
    end

    def redirect_to_archive(archive, event_type)
      redirect_to(
        signed_download_url_for_s3_key_and_filename(archive.s3_key, archive.download_filename),
        allow_other_host: true
      )
      create_consumption_event!(event_type)
      archive.record_download! if archive.on_demand?
    rescue Aws::S3::Errors::NotFound
      archive.mark_in_progress!
      archive.generate_zip_archive!
      flash[:warning] = ProductFilesArchive::PREPARING_DOWNLOAD_MESSAGE
      redirect_to(@url_redirect.download_page_url, allow_other_host: true)
    end

    def redirect_bundle_purchase_to_library_if_needed
      purchase = @url_redirect.purchase
      return unless purchase&.is_bundle_purchase?
      # The Library shows the products in the bundle, not the files of a post sent to its buyers.
      return if @url_redirect.with_product_files.is_a?(Installment)
      # A guest checkout mints no account, so /library — which requires one — offers a login for an
      # account that never existed. Every other guest purchase renders `/d/<token>` directly; the
      # bundle's own download page lists the members instead (gumroad-private#1720).
      return if purchase.purchaser_id.nil?
      # This buyer paid for the original content, which is on this page and not on a member purchase.
      return if purchase.made_before_bundle?
      # The library filters by `bundle_id`, which only the member purchases carry, so a bundle
      # whose members can't render there would land the buyer on an empty filtered library. Let
      # the download page render the bundle's own content instead — LibraryPresenter shows the
      # bundle row itself in exactly this case, and the two must agree (gumroad-private#1585).
      #
      # Scoped to the parent's purchaser because `User#purchases` is keyed on `purchaser_id`: a
      # member reassigned to (or never claimed by) that account still satisfies `visible_in_library`.
      # This runs before `check_permissions`, so anchor on the purchase, not the signed-in user.
      return if purchase.product_purchases.visible_in_library.where(purchaser_id: purchase.purchaser_id).none?

      # The app's purchase WebView has no cookies; /library only sees the session this request starts.
      sign_in_mobile_app_viewer
      return if performed?

      redirect_to bundle_library_url(purchase_id: params[:receipt] && @url_redirect.purchase.external_id), allow_other_host: true
    end

    # Built on the main app domain explicitly. This request can arrive on the seller's subdomain (or
    # custom domain), and /library requires authentication. A signed-out buyer would get bounced to
    # /login on the seller's host, which isn't routed there and 404s. Pinning the host to the app
    # domain keeps the login redirect on a host that routes it.
    def bundle_library_url(**params)
      library_url(bundles: @url_redirect.purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL, **params)
    end

    def sign_in_mobile_app_viewer
      return unless params[:access_token].present? && params[:mobile_token] == Api::Mobile::BaseController::MOBILE_TOKEN

      doorkeeper_authorize! :mobile_api
      # doorkeeper writes the 401/403 itself and does not stop the action; a rejected token must
      # not open a session, and the caller must return before the redirect it makes next.
      return if performed?

      sign_in_current_api_user
    end

    def redirect_to_coffee_page_if_needed
      return unless @url_redirect.referenced_link&.native_type == Link::NATIVE_TYPE_COFFEE

      # Checkout adds purchase_email; the receipt email's link does not, so opening that link later is not a new sale.
      flash[:coffee_purchase_id] = @url_redirect.purchase&.external_id if params[:purchase_email].present?
      redirect_to custom_domain_coffee_url(host: @url_redirect.seller.subdomain_with_protocol, purchase_email: params[:purchase_email], purchase_free: params[:purchase_free]), allow_other_host: true
    end

    def register_that_user_has_downloaded_product
      return if @url_redirect.nil?
      return if @file_download_failed
      return if download_page_polling_request?

      @url_redirect.increment!(:uses, 1)
      @url_redirect.mark_as_seen
      set_confirmed_redirect_cookie
    end

    def mark_rental_as_viewed
      @url_redirect.mark_rental_as_viewed!
    end

    # The pages a buyer is sent to when their content is gone. They exist to explain exactly this
    # situation, so they render rather than 404 when the underlying installment has been deleted
    # or emptied — otherwise the redirect below would land on a 404.
    CONTENT_UNAVAILABLE_ACTIONS = %w[expired rental_expired_page membership_inactive_page].freeze

    # Access to this content has ended, or the content itself is gone. Ordinary page loads answer
    # with the 404 they always did; the buyer content page's background polls get moved to the
    # expired page instead.
    #
    # The reason polls need different treatment: the page deliberately drops a non-Inertia
    # response that comes back from the URL it polled, because that is what an edge challenge or
    # proxy error page looks like and reloading would just repeat it (see
    # app/javascript/utils/inertia_partial_reload.ts). A 404 rendered at the same `/d/:token` URL
    # is indistinguishable from that, so it would be swallowed and the buyer would keep looking at
    # content that has been withdrawn. A redirect moves them off the page, which is what every
    # other termination path here already does.
    def withdrawn_content_response
      if @url_redirect.present? && download_page_polling_request?
        return redirect_to url_redirect_expired_page_path(@url_redirect.token)
      end

      e404
    end

    def require_access_not_ended
      return unless @url_redirect.access_ended?

      action_name == "media_urls" ? e404_json : e404
    end

    def fetch_url_redirect
      @url_redirect = UrlRedirect.find_by(token: params[:id])
      return e404 if @url_redirect.nil?

      # 404 if the installment had some files when this url redirect was created but now it does not (i.e. if the installment was deleted, or the creator removed the files).
      return unless @url_redirect.installment.present?
      return if CONTENT_UNAVAILABLE_ACTIONS.include?(action_name)
      return withdrawn_content_response if @url_redirect.installment.deleted? || @url_redirect.installment.seller&.suspended?
      return if @url_redirect.referenced_link&.is_recurring_billing
      return withdrawn_content_response if @url_redirect.with_product_files.nil?

      has_files = @url_redirect.with_product_files.has_files?
      can_view_product_download_page_without_files =
        @url_redirect.installment.product_or_variant_type? &&
          @url_redirect.purchase_id.present?
      withdrawn_content_response if !has_files && !can_view_product_download_page_without_files
    end

    # The subscription owner can read any purchase in it; transferred memberships can leave
    # individual renewals attributed to the previous purchaser. Gift-origin subscriptions get no
    # bypass at all: Gift::ConvertToNonGiftService re-points subscription.user at the payer to
    # move BILLING ownership while the giftee keeps the seat, and a renewal charged before the
    # conversion carries the giftee as purchaser with no gift flag — only the surviving Gift row
    # on the true original purchase marks it. The gift lookup runs last so its extra queries
    # only fire for a viewer who actually owns the subscription.
    def viewer_owns_subscription?(purchase)
      return false if purchase.nil? || purchase.is_gift_receiver_purchase

      subscription = purchase.subscription
      user_signed_in? && subscription&.user.present? && logged_in_user == subscription.user &&
        subscription.true_original_purchase&.gift_given.nil?
    end

    def check_permissions
      fetch_url_redirect

      purchase = @url_redirect.purchase

      if purchase && (purchase.stripe_refunded || (purchase.chargeback_date.present? && !purchase.chargeback_reversed))
        # Every other way access ends here (rental expiry, revoked access, an inactive
        # membership, a mismatched purchaser) answers with a redirect, and the buyer content
        # page's background polls follow redirects. A refund or chargeback answered with a 404
        # is the one case that does not move the buyer anywhere, so polls get the expired page.
        return withdrawn_content_response
      end

      viewer_owns_subscription = viewer_owns_subscription?(purchase)

      return redirect_to url_redirect_check_purchaser_path(@url_redirect.token, next: request.path) if purchase && user_signed_in? && purchase.purchaser.present? && logged_in_user != purchase.purchaser && !viewer_owns_subscription && !logged_in_user.is_team_member? && !purchase.is_test_purchase?

      return redirect_to url_redirect_rental_expired_page_path(@url_redirect.token) if @url_redirect.rental_expired?

      return redirect_to url_redirect_expired_page_path(@url_redirect.token) if purchase && purchase.is_access_revoked

      if purchase && !purchase.subscription_grants_access?
        return redirect_to url_redirect_membership_inactive_page_path(@url_redirect.token)
      end

      if params[:access_token].present? && params[:mobile_token] == Api::Mobile::BaseController::MOBILE_TOKEN
        sign_in_mobile_app_viewer
        return if performed?
        return if purchase && purchase.purchaser && purchase.purchaser == logged_in_user
      end

      # A seller's own purchase carries the seller's public email, so the email/cookie/IP checks
      # below prove nothing about who holds the link; only the signed-in seller gets in.
      if purchase&.is_test_purchase?
        return if test_purchase_viewer?
        return e404 if user_signed_in?
        return redirect_to_app_login(request.fullpath)
      end

      # Confirmation asks for the purchase's own email, which a transferred membership's new owner
      # does not have — so clearing the gate above without clearing this one would only move them
      # from one dead end to another on any renewal the previous owner had already opened.
      return if buyer_email_gate_cleared?(purchase)

      forwardable_query_params = { id: @url_redirect.token, destination: params[:action] }
      forwardable_query_params[:display] = params[:display] if params[:display].present?
      redirect_to confirm_page_path(forwardable_query_params)
    end

    def create_consumption_event!(event_type)
      return if @file_download_failed

      ConsumptionEvent.create_event!(
        event_type:,
        platform: Platform::WEB,
        url_redirect_id: @url_redirect.id,
        product_file_id: @product_file&.id,
        purchase_id: @url_redirect.purchase_id,
        product_id: @url_redirect.purchase&.link_id || @url_redirect.link_id,
        folder_id: params[:folder_id],
        ip_address: request.remote_ip,
      )
    end

    def test_purchase_viewer?
      logged_in_user.present? && (@url_redirect.purchase.purchaser == logged_in_user || logged_in_user.is_team_member?)
    end

    # Also covers the delivery actions that skip check_permissions, and blocks claiming the purchase
    # with the seller's public email, which would otherwise turn it into an ordinary purchase.
    def require_seller_for_test_purchase
      return unless @url_redirect.purchase&.is_test_purchase?
      return if test_purchase_viewer?

      request.format.json? ? e404_json : e404
    end

    # The player is only for a purchase of a product with a live build. The flag is its kill switch.
    def require_product_build_player
      product = @url_redirect.referenced_link
      return e404 if @url_redirect.purchase.nil? || product.nil?
      return e404 unless Feature.active?(:product_build_player, product.user)

      e404 unless product.product_builds.live.exists?
    end

    def redirect_to_app_login(next_path)
      redirect_to login_url(next: next_path, host: DOMAIN, protocol: PROTOCOL), allow_other_host: true
    end

    def set_confirmed_redirect_cookie
      cookies.encrypted[:confirmed_redirect] = {
        value: @url_redirect.token,
        httponly: true
      }
    end

    def audio_durations_data
      @url_redirect.alive_product_files.where(filegroup: "audio").each_with_object({}) do |product_file, hash|
        hash[product_file.external_id] = product_file.content_length
      end
    end

    def latest_media_locations_data
      return {} if @url_redirect.purchase.nil? || @url_redirect.installment.present?

      product_files = @url_redirect.alive_product_files.select(:id, :filetype, :filegroup, :pagelength)
      media_locations_by_file = MediaLocation.max_consumed_at_by_file(purchase_id: @url_redirect.purchase.id).index_by(&:product_file_id)

      product_files.each_with_object({}) do |product_file, hash|
        hash[product_file.external_id] = product_file.media_location_for_download_page(media_locations_by_file[product_file.id])
      end
    end

    DOWNLOAD_PAGE_POLLING_PROPS = %w[audio_durations latest_media_locations].freeze

    def download_page_polling_request?
      # Only a request to the content page itself can be one of its polls. The action check
      # matters because an XHR follows a redirect with the original request's headers, so a poll
      # we send to the expired page arrives there still carrying the partial-reload headers —
      # without this, the expired page would classify it as a poll and redirect it to itself.
      return false unless action_name == "download_page"

      return false unless request.headers["X-Inertia"] == "true" &&
        request.headers["X-Inertia-Partial-Component"] == "UrlRedirects/DownloadPage" &&
        request.headers["X-Inertia-Partial-Data"].present?

      requested = request.headers["X-Inertia-Partial-Data"].split(",")
      (requested - DOWNLOAD_PAGE_POLLING_PROPS).empty?
    end

    def requested_download_page_polling_props
      requested = request.headers["X-Inertia-Partial-Data"].split(",")
      props = {}
      props[:audio_durations] = audio_durations_data if requested.include?("audio_durations")
      props[:latest_media_locations] = latest_media_locations_data if requested.include?("latest_media_locations")
      props
    end

    def set_download_page_meta_tags
      seller = @url_redirect.seller
      set_favicon_meta_tags(seller)
      set_meta_tag(title: @url_redirect.with_product_files.name == "Untitled" ? @url_redirect.referenced_link.name : @url_redirect.with_product_files.name)
      return if seller&.hide_gumroad_app_links?

      set_meta_tag(name: "apple-itunes-app", content: "app-id=#{IOS_APP_ID}, app-argument=#{@url_redirect.download_page_url}")
    end

    def create_download_page_view_consumption_event!
      return if download_page_polling_request?

      create_consumption_event!(ConsumptionEvent::EVENT_TYPE_VIEW)
    end

    # Title for a url_redirect page, built from the content's name and a suffix. Most url redirects
    # hang off a product, but a post sent to a creator's followers has neither a purchase nor a
    # product — `UrlRedirect.create(installment: self)` is all a follower post gets (see
    # Installment#generate_url_redirect_for_follower) — so `referenced_link` is nil for them and
    # reading `.name` off it would 500 the page. Fall back to the post's own name, and then to
    # nothing, so the page always renders.
    def content_page_title(suffix)
      content_name = @url_redirect.referenced_link&.name.presence ||
        @url_redirect.installment&.displayed_name.presence

      content_name.present? ? "#{content_name} - #{suffix}" : suffix
    end

    # True once the request has shown it comes from the buyer: the confirmed-email cookie, the
    # signed-in purchaser or subscription owner, or the purchase's IP. A link that has never been
    # opened, an imported customer and a url_redirect without a purchase need no proof.
    def buyer_email_gate_cleared?(purchase)
      return true if purchase.nil? || !@url_redirect.has_been_seen || @url_redirect.imported_customer.present?

      cookies.encrypted[:confirmed_redirect] == @url_redirect.token ||
        viewer_owns_subscription?(purchase) ||
        (purchase.purchaser.present? && purchase.purchaser == logged_in_user) ||
        purchase.ip_address == request.remote_ip
    end

    # The expired, rental-expired and inactive-membership pages are reached by the token alone,
    # before the email gate, so they hold back the buyer's email and its digest unless the request
    # would clear the gate.
    def unavailable_page_props(reason_code)
      content_unavailability_reason_code = UrlRedirectPresenter::CONTENT_UNAVAILABILITY_REASON_CODES[reason_code]
      extra_props = common_props.merge(content_unavailability_reason_code:)
      purchase = @url_redirect.purchase
      buyer_verified = purchase&.is_test_purchase? ? test_purchase_viewer? : buyer_email_gate_cleared?(purchase)
      UrlRedirectPresenter.new(url_redirect: @url_redirect, logged_in_user:, buyer_verified:).download_page_without_content_props(extra_props)
    end

    def common_props
      add_to_library_option = if @url_redirect.purchase && @url_redirect.purchase.purchaser.nil? && !@url_redirect.purchase.claim_by_seller?(logged_in_user)
        logged_in_user.present? ? AddToLibraryOption::ADD_TO_LIBRARY_BUTTON : AddToLibraryOption::SIGNUP_FORM
      else
        AddToLibraryOption::NONE
      end

      {
        is_mobile_app_web_view: params[:display] == "mobile_app",
        content_unavailability_reason_code: @content_unavailability_reason_code,
        add_to_library_option:,
      }
    end
end
