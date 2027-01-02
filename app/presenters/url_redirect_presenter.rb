# frozen_string_literal: true

class UrlRedirectPresenter
  include Rails.application.routes.url_helpers
  include ProductsHelper
  include ActionView::Helpers::TextHelper

  CONTENT_UNAVAILABILITY_REASON_CODES = {
    inactive_membership: "inactive_membership",
    rental_expired: "rental_expired",
    access_expired: "access_expired",
    email_confirmation_required: "email_confirmation_required",
  }.freeze

  BUNDLE_PRODUCT_THUMBNAIL_ASSOCIATIONS = {
    display_asset_previews: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
    thumbnail_alive: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
  }.freeze
  private_constant :BUNDLE_PRODUCT_THUMBNAIL_ASSOCIATIONS

  attr_reader :url_redirect, :logged_in_user, :product, :purchase

  # `buyer_verified:` says whether the request has cleared the email gate. The confirm page never
  # has; the expired, rental-expired and inactive-membership pages are reached by the token alone,
  # so their caller passes what the gate would decide. Left nil, it follows the reason code.
  def initialize(url_redirect:, logged_in_user: nil, buyer_verified: nil)
    @url_redirect = url_redirect
    @buyer_verified = buyer_verified
    @logged_in_user = logged_in_user
    @product = url_redirect.referenced_link
    @purchase = url_redirect.purchase
  end

  def download_attributes
    files = url_redirect.alive_product_files.includes(:alive_subtitle_files, :product_build).with_attached_thumbnail.in_order
    folder_ids_with_files = files.map(&:folder_id).compact
    product_folders = url_redirect.referenced_link&.product_folders&.where(id: folder_ids_with_files)&.in_order || []
    commission = purchase&.commission

    folders = product_folders.map do |folder|
      {
        type: "folder",
        id: folder.external_id,
        name: folder.name,
        children: files.filter_map { |file| map_file(file) if file.folder_id === folder.id }
      }
    end

    {
      content_items: (folders || []) + files.filter_map { |file| map_file(file) if !file.external_folder_id } + (commission&.is_completed? ? commission.files.map { |file| map_commission_file(file) } : [])
    }
  end

  def download_page_with_content_props(extra_props = {})
    {
      content: content_props,
      product_has_third_party_analytics: product_with_seller&.has_third_party_analytics?("receipt"),
      seller_analytics: seller_analytics_props,
      video_casting_enabled: url_redirect.video_casting_enabled?,
      custom_styles: extra_props[:is_mobile_app_web_view] ? nil : store_theme_styles,
    }.merge(download_page_layout_props).merge(extra_props)
  end

  def download_page_without_content_props(extra_props = {})
    buyer_verified = @buyer_verified
    buyer_verified = extra_props[:content_unavailability_reason_code] != CONTENT_UNAVAILABILITY_REASON_CODES[:email_confirmation_required] if buyer_verified.nil?
    download_page_layout_props(buyer_verified:).merge(extra_props)
  end

  def stream_page_props(product_file:)
    videos_playlist = url_redirect.video_files_playlist(product_file)

    {
      playlist: videos_playlist[:playlist],
      index_to_play: videos_playlist[:index_to_play].to_i,
      url_redirect_id: url_redirect.external_id,
      purchase_id: purchase&.external_id,
      should_show_transcoding_notice: show_transcoding_notice?,
      transcode_on_first_sale: product_file.link&.transcode_videos_on_purchase.present?,
      video_casting_enabled: url_redirect.video_casting_enabled?,
      token: url_redirect.token,
    }
  end

  def read_page_props(product_file:, read_url:, title:)
    {
      read_id: product_file.external_id,
      url: read_url,
      url_redirect_id: url_redirect.external_id,
      purchase_id: purchase&.external_id,
      product_file_id: product_file.external_id,
      latest_media_location: product_file.latest_media_location_for(purchase),
      title:,
      # Tells the Read page which in-browser reader to mount: pdf.js for PDFs,
      # epub.js for EPUBs. `browser_readable?` guarantees one of the two.
      file_type: product_file.epub? ? "epub" : "pdf",
    }.merge(pdf_reader_control_props(product_file))
  end

  private
    def pdf_reader_control_props(product_file)
      return {} unless product_file.pdf? && Feature.active?(:pdf_reader_controls, product_file.user)

      # A buyer who can download the file is not bound by limits on the reader.
      limits = product_file.stream_only? ? { copy_word_limit: product_file.copy_word_limit, print_limit: product_file.print_limit } : {}
      { continuous_scroll_enabled: true, **limits.compact }
    end

    def seller_analytics_props
      PurchaseSellerAnalyticsPresenter.new(purchase).props
    end

    # A prop and not a meta tag: the page polls, and every partial Inertia response replaces the
    # page's meta tags with the defaults, which would drop the theme a few seconds after load.
    #
    # A seller who never chose a look sends nothing, so their buyers keep the page's own look,
    # which follows the reader's light or dark mode.
    def store_theme_styles
      seller = url_redirect.with_product_files&.user
      return if seller.nil? || !Feature.active?(:download_page_store_theme, seller)

      profile = seller.seller_profile
      profile.custom_styles_with_visible_indicator.presence unless profile.default_theme?
    end

    def product_with_seller
      purchase.link if purchase&.link&.user
    end

    def download_page_layout_props(buyer_verified: true)
      review = purchase&.original_product_review
      call = purchase&.call

      receipt_purchase = purchase&.receipt_purchase
      subscription = purchase&.access_subscription

      {
        terms_page_url: HomePageLinkService.terms,
        token: url_redirect.token,
        redirect_id: url_redirect.external_id,
        purchase: purchase.present? ? {
          id: purchase.external_id,
          # The purchase the receipt and invoice links point at; equal to `id` for a one-off purchase.
          receipt_purchase_id: receipt_purchase&.external_id,
          # The email and the digest derived from it stay off the page until the request proves
          # it is the buyer's: the digest authorises writing the buyer's review.
          email: buyer_verified ? purchase.email : nil,
          free: purchase.free_purchase?,
          seller_name: purchase.seller.name_or_username,
          email_digest: buyer_verified ? purchase.email_digest : nil,
          created_at: purchase.created_at,
          is_archived: purchase.is_archived,
          # Whether an invoice can be produced at all for the purchase the receipt/invoice links
          # point at. The download page shows its "Generate invoice" link only when this is true,
          # matching the gate the receipt already applies (Purchase#has_invoice? — false for free
          # purchases and for memberships still in their free trial, neither of which has an amount
          # to invoice). Sent as a plain boolean rather than the URL itself because the invoice URL
          # embeds the buyer's email, which must not reach the page when email confirmation is
          # still pending; the frontend builds the URL from the id it already has.
          has_invoice: receipt_purchase.present? && receipt_purchase.has_invoice?,
          product_permalink: purchase.link&.unique_permalink,
          product_id: purchase.link&.external_id,
          product_name: purchase.link&.name,
          variant_id: url_redirect.with_product_files&.is_a?(BaseVariant) ? url_redirect.with_product_files.external_id : nil,
          product_long_url: product_with_seller&.long_url,
          allows_review: purchase.allows_review?,
          product_available: !purchase.link&.deleted?,
          disable_reviews_after_year: purchase.seller.disable_reviews_after_year?,
          review: review.present? ? ProductReviewPresenter.new(review).review_form_props : nil,
          review_account_name: purchase.rater_account_name,
          membership: subscription.present? ? {
            has_active_subscription: purchase.has_active_subscription?,
            subscription_id: subscription.external_id,
            is_subscription_ended: subscription.ended?,
            is_installment_plan_completed: subscription.is_installment_plan? && subscription.charges_completed?,
            is_subscription_cancelled_or_failed: subscription.cancelled_or_failed?,
            is_alive_or_restartable: subscription.alive_or_restartable?,
            in_free_trial: subscription.in_free_trial?,
            is_installment_plan: subscription.is_installment_plan,
          } : nil,
          purchase_custom_fields: purchase.purchase_custom_fields.is_post_purchase.with_attached_files.where.not(custom_field_id: nil).map do |purchase_custom_field|
            field_data = {
              custom_field_id: ObfuscateIds.encrypt(purchase_custom_field.custom_field_id),
              type: CustomField::FIELD_TYPE_TO_NODE_TYPE_MAPPING[purchase_custom_field.field_type],
            }

            if purchase_custom_field.field_type == CustomField::TYPE_FILE
              field_data[:files] = purchase_custom_field.files.map do |file|
                {
                  name: File.basename(file.filename.to_s, ".*"),
                  size: file.byte_size,
                  extension: File.extname(file.filename.to_s).delete(".").upcase,
                }
              end
            else
              field_data[:value] = purchase_custom_field.value
            end
            field_data
          end,
          call: call.present? ? {
            start_time: call.start_time,
            end_time: call.end_time,
            url: call.call_url.presence,
          } : nil,
        } : nil,
      }
    end

    def content_props
      product_files = url_redirect.alive_product_files.in_order
      rich_content_pages = url_redirect.rich_content_json.presence

      {
        license:,
        content_items: download_attributes[:content_items],
        **commission_deliverables_props,
        bundle_products: bundle_product_props,
        is_bundle_page: bundle_page?,
        rich_content_pages:,
        last_content_page_id: purchase&.last_content_page_id,
        posts: posts(rich_content_pages),
        video_transcoding_info:,
        custom_receipt: nil,
        discord: purchase.present? && DiscordIntegration.is_enabled_for(purchase) ? {
          connected: DiscordIntegration.discord_user_id_for(purchase).present?
        } : nil,
        community_chat_url:,
        hide_gumroad_app_links: url_redirect.with_product_files&.user&.hide_gumroad_app_links? || false,
        ios_app_url: IOS_APP_STORE_URL,
        android_app_url: ANDROID_APP_STORE_URL,
        download_all_button: download_all_button_props(product_files),
      }
    end

    # A post's ZIP holds the post's files. A bundle page's ZIP is the one the Library offers: the
    # files of the bundle and of its products.
    def download_all_button_props(product_files)
      owner = url_redirect.with_product_files
      if owner.is_a?(Installment)
        { name: owner.name } if product_files.any? && owner.post_archive_buildable?
      elsif bundle_page?
        { name: product.name } if url_redirect.bundle_archive_offered?
      end
    end

    # Whether this is the page of a bundle that has content of its own: it shows that content, then
    # the products in the bundle. The page of a post to the bundle's buyers is not one.
    def bundle_page?
      return @bundle_page if defined?(@bundle_page)

      @bundle_page = purchase.present? && purchase.is_bundle_purchase? && purchase.link.has_bundle_page? &&
        !url_redirect.with_product_files.is_a?(Installment)
    end

    # Each product's URL is its access token. Once an account holds this purchase, the page lists only
    # the products in that account's Library (and only on a bundle page: every other bundle opens in
    # the Library) and the ones that the same email bought and no account has claimed yet.
    def bundle_product_props
      return [] unless purchase&.is_bundle_purchase?

      members = purchase.product_purchases_in_bundle_order(
        purchase.product_purchases.includes(:url_redirect, link: BUNDLE_PRODUCT_THUMBNAIL_ASSOCIATIONS)
      )
      # The Library leaves out a seller's test purchase, so its products are all listed here.
      if purchase.purchaser_id.present? && !purchase.test_successful?
        in_library_ids = bundle_page? ? purchase.product_purchases.visible_in_library.where(purchaser_id: purchase.purchaser_id).ids : []
        members.select! do |member|
          next in_library_ids.include?(member.id) if member.purchaser_id.present?

          purchase.email.present? && member.email.to_s.casecmp?(purchase.email)
        end
      end

      members.filter_map do |member|
        next unless member.has_download_page?

        {
          id: member.link.external_id,
          name: member.link.name,
          thumbnail_url: member.link.thumbnail_or_cover_url,
          url: member.url_redirect.download_page_url,
          url_redirect_external_id: member.url_redirect.external_id,
        }
      end
    end

    def posts(rich_content_pages)
      return [] if rich_content_pages.present? && !url_redirect.has_embedded_posts?

      purchase_ids = if purchase && product
        # If the user has bought this product before/after this specific purchase, show those posts too.
        product.sales.for_displaying_installments(email: purchase.email).ids
      elsif purchase
        [purchase.id]
      end
      purchases = Purchase.where(id: purchase_ids)
      Purchase.product_installments(purchase_ids:).map do |post|
        post_purchase = purchases.find { |record| record.link_id == post.link_id } || purchase
        return unless post_purchase.present?

        seller_domain = if post.user.custom_domain&.active?
          post.user.custom_domain.domain
        else
          post.user.subdomain
        end
        view_url_payload = {
          username: post.user.username.presence || post.user.external_id,
          slug: post.slug,
          purchase_id: post_purchase.external_id,
          host: seller_domain,
          protocol: PROTOCOL
        }
        view_url = if seller_domain
          custom_domain_view_post_url(view_url_payload)
        else
          view_url_payload[:host] = UrlService.domain_with_protocol
          view_post_url(view_url_payload)
        end

        {
          id: post.external_id,
          name: post.displayed_name,
          action_at: post.action_at_for_purchases(purchase_ids),
          view_url:
        }
      end.compact
    end

    def license
      license_key = purchase&.license_key || url_redirect.imported_customer&.license_key
      return unless license_key

      {
        license_key:,
        is_multiseat_license: purchase&.is_multiseat_license,
        seats: purchase&.quantity
      }
    end

    def map_file(file)
      media_location = media_locations_by_file[file.id]
      download_url = url_redirect.is_file_downloadable?(file) ? url_redirect_download_product_files_path(url_redirect.token, { product_file_ids: [file.external_id] }) : nil
      # A promoted web build's zip is labelled for the buyer; every hand-uploaded file leaves it nil.
      web_build = file.is_a?(ProductFile) ? file.web_build_summary(purchase) : nil

      {
        type: "file",
        file_name: file.name_displayable,
        description: file.description,
        extension: file.display_extension,
        web_build:,
        file_size: file.size,
        pagelength: (file.epub? ? nil : file.pagelength),
        duration: file.duration,
        id: file.external_id,
        download_url:,
        # The shared folder ZIP skips stream_only files, including ones this buyer was granted.
        archivable: file.archivable?,
        # The original, not the thumbnail: texture buyers judge texel detail at 1:1.
        view_url: file.browser_renderable_image? ? download_url : nil,
        stream_url: file.streamable? ? url_redirect_stream_page_for_product_file_path(url_redirect.token, file.external_id) : nil,
        kindle_data: file.can_send_to_kindle? && !file.try(:hide_kindle_and_read_buttons?) ?
                       { email: logged_in_user&.kindle_email, icon_url: ActionController::Base.helpers.image_path("white-15.png") } :
                       nil,
        latest_media_location: file.media_location_for_download_page(media_location),
        content_length: file.content_length,
        isbn: file.isbn,
        # A file with downloads disabled keeps its reader: for a document that is the only
        # way to open it, whatever the seller's button opt-out says.
        read_url: file.browser_readable? && (!file.try(:hide_kindle_and_read_buttons?) || file.try(:stream_only?)) ? (
          file.is_a?(Link) ? url_redirect_read_url(url_redirect.token) : file.is_a?(ProductFile) ? url_redirect_read_for_product_file_path(url_redirect.token, file.external_id) : nil
        ) : nil,
        external_link_url: file.external_link? ? file.url : nil,
        subtitle_files: file.alive_subtitle_files.filter_map do |subtitle_file|
          signed_url = file.safe_signed_download_url(subtitle_file.s3_key, subtitle_file.s3_filename, is_video: true)
          # A subtitle whose stored object is gone is left out of the page, as in ProductFile#as_json
          # and #subtitle_files_for_mobile. Raising here failed the whole download page for every
          # file in the product (Sentry GUMROAD-2F7).
          next if signed_url.nil?

          {
            url: subtitle_file.url,
            file_name: subtitle_file.s3_display_name,
            extension: subtitle_file.s3_display_extension,
            language: subtitle_file.language,
            file_size: subtitle_file.size,
            download_url: url_redirect_download_subtitle_file_path(url_redirect.token, file.external_id, subtitle_file.external_id),
            signed_url:,
            # What the video player should load as the caption track: the
            # serve-time SRT→VTT conversion endpoint, which returns WebVTT with
            # explicit centered cue positioning so iOS Safari's native caption
            # renderer doesn't pin the cues to the right edge of the video.
            # See https://github.com/antiwork/gumroad/issues/6043
            vtt_url: url_redirect_subtitle_file_vtt_path(url_redirect.token, file.external_id, subtitle_file.external_id)
          }
        end,
        pdf_stamp_enabled: file.pdf_stamp_enabled?,
        processing: file.pdf_stamp_enabled? && url_redirect.alive_stamped_pdfs.find_by(product_file_id: file.id).blank?,
        thumbnail_url: file.thumbnail_url,
        # Pixel dimensions of the uploaded video, so the download page can shape the
        # player frame to the real aspect ratio instead of assuming 16:9 landscape.
        # Portrait video (phone-filmed courses etc.) is otherwise pillarboxed into a
        # landscape box. Nil for non-video files and for videos uploaded before we
        # started recording dimensions; the page falls back to 16:9 in that case.
        # See https://github.com/antiwork/gumroad-private/issues/1392
        width: file.streamable? ? file.try(:width) : nil,
        height: file.streamable? ? file.try(:height) : nil
      }
    end

    def show_transcoding_notice?
      logged_in_user.present? && logged_in_user == url_redirect.seller && !url_redirect.with_product_files.has_been_transcoded?
    end

    def video_transcoding_info
      return unless url_redirect.rich_content_json.present?
      return unless url_redirect.alive_product_files.any?(&:streamable?)
      return unless show_transcoding_notice?

      { transcode_on_first_sale: product&.transcode_videos_on_purchase.present? }
    end

    def commission_deliverables_props
      commission = purchase&.commission
      return {} unless commission&.is_completed?

      { commission_deliverables: commission.files.map { |file| map_commission_file(file) } }
    end

    def media_locations_by_file
      @_media_locations_by_file ||= purchase.present? ? MediaLocation.max_consumed_at_by_file(purchase_id: purchase.id).index_by(&:product_file_id) : {}
    end

    def map_commission_file(file)
      {
        type: "file",
        file_name: File.basename(file.filename.to_s, ".*"),
        description: nil,
        extension: File.extname(file.filename.to_s).delete(".").upcase,
        file_size: file.byte_size,
        pagelength: nil,
        duration: nil,
        id: file.signed_id,
        download_url: file.blob.url,
        view_url: nil,
        stream_url: nil,
        kindle_data: nil,
        latest_media_location: nil,
        content_length: nil,
        read_url: nil,
        external_link_url: nil,
        subtitle_files: [],
        pdf_stamp_enabled: false,
        processing: false,
        thumbnail_url: nil,
        width: nil,
        height: nil,
      }
    end

    def community_chat_url
      return unless purchase.present? && product.community_chat_enabled? && product.active_community.present?

      path = community_path(purchase.seller.external_id, product.active_community.external_id)

      return signup_path(email: purchase.email, next: path) if purchase.purchaser_id.blank?

      logged_in_user.present? ? path : login_path(email: purchase.email, next: path)
    end
end
