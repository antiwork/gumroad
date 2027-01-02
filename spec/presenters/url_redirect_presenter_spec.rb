# frozen_string_literal: true

require "spec_helper"

describe UrlRedirectPresenter do
  include Rails.application.routes.url_helpers

  describe "#download_attributes" do
    it "returns all necessary attributes for the download page" do
      allow_any_instance_of(SignedUrlHelper).to receive(:signed_download_url_for_s3_key_and_filename).and_return("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/4768692737035/bb69798a4a694e19a0976390a7e40e6b/original/chapter1.srt?X-Amz-Signature=test")

      product = create(:product)
      folder = create(:product_folder, link: product, name: "Folder")
      file = create(:streamable_video, link: product)
      folder_file = create(:readable_document, link: product, display_name: "Display Name", description: "Description", folder_id: folder.id, pagelength: 3, size: 50)
      subtitle_file = create(:subtitle_file, product_file: file)
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)
      user = create(:user)
      file_media_location = create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                                    product_file_id: file.id, product_id: product.id, location: 3)
      folder_file_media_location = create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                                           product_file_id: folder_file.id, product_id: product.id, location: 2)
      instance = described_class.new(url_redirect:, logged_in_user: user)
      expect(instance.download_attributes).to eq(content_items: [{ type: "folder",
                                                                   id: folder.external_id, name: folder.name,
                                                                   children: [{
                                                                     type: "file",
                                                                     extension: "PDF",
                                                                     file_name: "Display Name",
                                                                     description: "Description",
                                                                     web_build: nil,
                                                                     file_size: 50,
                                                                     isbn: nil,
                                                                     id: folder_file.external_id,
                                                                     pagelength: 3,
                                                                     duration: nil,
                                                                     subtitle_files: [],
                                                                     download_url: url_redirect_download_product_files_path(url_redirect.token, { product_file_ids: [folder_file.external_id] }),
                                                                     archivable: true,
                                                                     view_url: nil,
                                                                     stream_url: nil,
                                                                     kindle_data: { email: user.kindle_email, icon_url: ActionController::Base.helpers.image_path("white-15.png") },
                                                                     read_url: url_redirect_read_for_product_file_path(url_redirect.token, folder_file.external_id),
                                                                     latest_media_location: folder_file_media_location.as_json,
                                                                     content_length: folder_file.content_length,
                                                                     external_link_url: nil,
                                                                     pdf_stamp_enabled: false,
                                                                     processing: false,
                                                                     thumbnail_url: nil,
                                                                     width: nil,
                                                                     height: nil,
                                                                   }]
                                                                 },
                                                                 {
                                                                   type: "file",
                                                                   extension: "MOV",
                                                                   file_name: "ScreenRecording",
                                                                   description: nil,
                                                                   web_build: nil,
                                                                   file_size: nil,
                                                                   id: file.external_id,
                                                                   pagelength: nil,
                                                                   duration: nil,
                                                                   isbn: nil,
                                                                   subtitle_files: [
                                                                     url: subtitle_file.url,
                                                                     file_name: subtitle_file.s3_display_name,
                                                                     extension: subtitle_file.s3_display_extension,
                                                                     language: subtitle_file.language,
                                                                     file_size: subtitle_file.size,
                                                                     download_url: url_redirect_download_subtitle_file_path(url_redirect.token, file.external_id, subtitle_file.external_id),
                                                                     signed_url: file.signed_download_url_for_s3_key_and_filename(subtitle_file.s3_key, subtitle_file.s3_display_name, is_video: true),
                                                                     vtt_url: url_redirect_subtitle_file_vtt_path(url_redirect.token, file.external_id, subtitle_file.external_id),
                                                                   ],
                                                                   download_url: url_redirect_download_product_files_path(url_redirect.token, { product_file_ids: [file.external_id] }),
                                                                   archivable: true,
                                                                   view_url: nil,
                                                                   stream_url: url_redirect_stream_page_for_product_file_path(url_redirect.token, file.external_id),
                                                                   kindle_data: nil,
                                                                   read_url: nil,
                                                                   latest_media_location: file_media_location.as_json,
                                                                   content_length: file.content_length,
                                                                   external_link_url: nil,
                                                                   pdf_stamp_enabled: false,
                                                                   processing: false,
                                                                   thumbnail_url: nil,
                                                                   width: nil,
                                                                   height: nil,
                                                                 }])
    end

    it "nulls kindle_data and read_url when the seller has hidden the Kindle and Read buttons for the file" do
      product = create(:product)
      create(:readable_document, link: product, display_name: "Readable PDF", hide_kindle_and_read_buttons: true)
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)
      user = create(:user)
      instance = described_class.new(url_redirect:, logged_in_user: user)

      file_item = instance.download_attributes[:content_items].sole
      expect(file_item[:kindle_data]).to be_nil
      expect(file_item[:read_url]).to be_nil
      expect(file_item[:download_url]).to be_present
    end

    it "keeps the reader and drops the download link for a document with downloads disabled" do
      product = create(:product)
      file = create(:readable_document, link: product, display_name: "Readable PDF", stream_only: true, hide_kindle_and_read_buttons: true)
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)
      instance = described_class.new(url_redirect:, logged_in_user: create(:user))

      file_item = instance.download_attributes[:content_items].sole
      expect(file_item[:download_url]).to be_nil
      expect(file_item[:kindle_data]).to be_nil
      expect(file_item[:read_url]).to eq(url_redirect_read_for_product_file_path(url_redirect.token, file.external_id))
    end

    it "gives a granted buyer the download link and marks the file as left out of the folder ZIP" do
      product = create(:product)
      file = create(:readable_document, link: product, stream_only: true)
      url_redirect = create(:url_redirect, purchase: create(:purchase, link: product))
      other_redirect = create(:url_redirect, purchase: create(:purchase, link: product))
      create(:product_file_download_grant, url_redirect:, product_file: file)

      granted_item = described_class.new(url_redirect:, logged_in_user: nil).download_attributes[:content_items].sole
      other_item = described_class.new(url_redirect: other_redirect, logged_in_user: nil).download_attributes[:content_items].sole

      expect(granted_item).to include(download_url: url_redirect_download_product_files_path(url_redirect.token, { product_file_ids: [file.external_id] }), archivable: false)
      expect(other_item).to include(download_url: nil, archivable: false)
    end

    it "omits empty folders" do
      product = create(:product)

      folder_one = create(:product_folder, link: product, name: "Folder 1")
      create(:product_folder, link: product, name: "Empty folder")

      create(:readable_document, link: product, display_name: "File in Folder 1", folder_id: folder_one.id)

      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)
      user = create(:user)
      instance = described_class.new(url_redirect:, logged_in_user: user)

      content_items = instance.download_attributes[:content_items]
      expect(content_items.length).to eq(1)

      item_one = content_items[0]
      expect(item_one[:type]).to eq("folder")
      expect(item_one[:name]).to eq("Folder 1")
      expect(item_one[:children].length).to eq(1)
      expect(item_one[:children][0][:file_name]).to eq("File in Folder 1")
    end

    it "includes thumbnail_url for product files that have thumbnails" do
      product = create(:product)
      file = create(:streamable_video, link: product)
      file.thumbnail.attach(io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")), filename: "smilie.png")
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)
      user = create(:user)
      instance = described_class.new(url_redirect:, logged_in_user: user)

      content_items = instance.download_attributes[:content_items]
      expect(content_items.length).to eq(1)
      expect(content_items.first[:thumbnail_url]).to eq("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{file.thumbnail_variant.key}")
    end

    it "includes the recorded pixel dimensions for video files so the player frame can match their shape" do
      product = create(:product)
      portrait = create(:streamable_video, link: product, width: 1080, height: 1920)
      landscape = create(:streamable_video, link: product, width: 1920, height: 1080)
      unmeasured = create(:streamable_video, link: product, width: nil, height: nil)
      pdf = create(:readable_document, link: product)
      purchase = create(:free_purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)

      content_items = described_class.new(url_redirect:, logged_in_user: purchase.purchaser).download_attributes[:content_items]
      by_id = content_items.index_by { _1[:id] }

      expect(by_id[portrait.external_id]&.values_at(:width, :height)).to eq([1080, 1920])
      expect(by_id[landscape.external_id]&.values_at(:width, :height)).to eq([1920, 1080])
      expect(by_id[unmeasured.external_id]&.values_at(:width, :height)).to eq([nil, nil])
      expect(by_id[pdf.external_id]&.values_at(:width, :height)).to eq([nil, nil])
    end

    it "keeps a known oversized EPUB download-only while allowing an unknown size" do
      product = create(:product)
      unknown_size = create(:epub_product_file, link: product, size: nil)
      oversized = create(:epub_product_file, link: product, size: ProductFile::MAX_EPUB_READER_ARCHIVE_SIZE + 1)
      purchase = create(:purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)

      content_items = described_class.new(url_redirect:, logged_in_user: purchase.purchaser).download_attributes[:content_items]
      unknown_size_props = content_items.find { _1[:id] == unknown_size.external_id }
      oversized_props = content_items.find { _1[:id] == oversized.external_id }

      expect(unknown_size_props&.fetch(:read_url)).to eq(url_redirect_read_for_product_file_path(url_redirect.token, unknown_size.external_id))
      expect(oversized_props&.fetch(:read_url)).to be_nil
      expect(oversized_props&.fetch(:download_url)).to be_present
    end

    it "leaves out a subtitle file whose S3 object is missing instead of failing the page" do
      product = create(:product)
      file = create(:streamable_video, link: product)
      present = create(:subtitle_file, product_file: file, language: "English")
      missing = create(:subtitle_file, product_file: file, language: "Spanish")
      purchase = create(:free_purchase, link: product)
      url_redirect = create(:url_redirect, purchase:)

      allow_any_instance_of(SignedUrlHelper).to receive(:signed_download_url_for_s3_key_and_filename).and_return("https://example.com/present.srt")
      allow_any_instance_of(SignedUrlHelper).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(missing.s3_key, missing.s3_filename, is_video: true)
          .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found")))

      content_items = described_class.new(url_redirect:, logged_in_user: purchase.purchaser).download_attributes[:content_items]
      subtitles = content_items.find { _1[:id] == file.external_id }.fetch(:subtitle_files)

      expect(subtitles.map { _1[:language] }).to eq([present.language])
      expect(subtitles.sole[:signed_url]).to eq("https://example.com/present.srt")
    end
  end

  describe "#download_page_with_content_props" do
    before do
      @user = create(:user, name: "John Doe")
      @product = create(:product, user: @user)
      @purchase = create(:purchase, link: @product, is_bundle_product_purchase: true)
      create(:bundle_product_purchase, product_purchase: @purchase, bundle_purchase: create(:purchase, link: @product, seller: @user, email: @purchase.email))

      @installment = create(:seller_installment, seller: @product.user, published_at: 1.day.ago, send_emails: false, shown_on_profile: true)
      @url_redirect = create(:url_redirect, purchase: @purchase)
      @props = {
        content: {
          license: nil,
          rich_content_pages: nil,
          last_content_page_id: nil,
          content_items: [],
          bundle_products: [],
          is_bundle_page: false,
          posts: [],
          video_transcoding_info: nil,
          custom_receipt: nil,
          discord: nil,
          community_chat_url: nil,
          download_all_button: nil,
          hide_gumroad_app_links: false,
          ios_app_url: IOS_APP_STORE_URL,
          android_app_url: ANDROID_APP_STORE_URL,
        },
        terms_page_url: HomePageLinkService.terms,
        token: @url_redirect.token,
        redirect_id: @url_redirect.external_id,
        product_has_third_party_analytics: false,
        seller_analytics: nil,
        video_casting_enabled: false,
        custom_styles: nil,
        purchase: {
          id: @purchase.external_id,
          receipt_purchase_id: @purchase.bundle_purchase.external_id,
          created_at: @purchase.created_at,
          email: @purchase.email,
          free: false,
          seller_name: @purchase.seller.name_or_username,
          email_digest: @purchase.email_digest,
          is_archived: false,
          has_invoice: true,
          product_long_url: @product.long_url,
          product_id: @product.external_id,
          product_name: @product.name,
          variant_id: nil,
          product_permalink: @product.unique_permalink,
          allows_review: true,
          product_available: true,
          disable_reviews_after_year: false,
          review: nil,
          review_account_name: nil,
          membership: nil,
          purchase_custom_fields: [],
          call: nil,
        },
      }
    end

    it "returns all props for DownloadPageWithContent component" do
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

      @props[:content][:posts] = [{
        id: @installment.external_id,
        name: @installment.displayed_name,
        action_at: @installment.action_at_for_purchases([@purchase.id]),
        view_url: custom_domain_view_post_url(
          username: @installment.user.username,
          slug: @installment.slug,
          purchase_id: @purchase.external_id,
          host: @user.subdomain,
          protocol: PROTOCOL
        )
      }]
      expect(instance.download_page_with_content_props).to eq(@props)
    end

    describe "hide_gumroad_app_links" do
      def app_links_hidden?(url_redirect, logged_in_user: nil)
        described_class.new(url_redirect:, logged_in_user:).download_page_with_content_props[:content][:hide_gumroad_app_links]
      end

      it "follows the setting of the product's seller, not the one of the logged-in buyer" do
        buyer = create(:user, hide_gumroad_app_links: true)
        expect(app_links_hidden?(@url_redirect, logged_in_user: buyer)).to be(false)

        @user.update!(hide_gumroad_app_links: true)
        expect(app_links_hidden?(UrlRedirect.find(@url_redirect.id), logged_in_user: create(:user))).to be(true)
      end

      it "follows the seller's setting on a bundle" do
        purchase = create(:purchase, link: create(:product, :bundle, user: @user), is_bundle_purchase: true)
        @user.update!(hide_gumroad_app_links: true)

        expect(app_links_hidden?(create(:url_redirect, purchase:))).to be(true)
      end

      it "follows the seller's setting on a post sent to followers, which has no purchase" do
        post = create(:follower_installment, seller: create(:user, hide_gumroad_app_links: true))

        expect(app_links_hidden?(create(:installment_url_redirect, installment: post))).to be(true)
      end
    end

    describe "custom_styles" do
      let(:presenter) { described_class.new(url_redirect: @url_redirect, logged_in_user: nil) }

      before { create(:seller_profile, seller: @user, highlight_color: "#009a49", background_color: "#000000") }

      it "is nil while the flag is off for the seller" do
        Feature.activate_user(:download_page_store_theme, create(:user))

        expect(presenter.download_page_with_content_props[:custom_styles]).to be_nil
      end

      it "is the seller's store theme once the flag is on for the seller" do
        Feature.activate_user(:download_page_store_theme, @user)

        styles = presenter.download_page_with_content_props[:custom_styles]
        expect(styles).to eq(@user.reload.seller_profile.custom_styles_with_visible_indicator)
        expect(styles).to include("--accent: 0 154 73", "--filled: 0 0 0")
      end

      it "is nil for a seller who never changed the default look, so the page keeps following dark mode" do
        Feature.activate_user(:download_page_store_theme, @user)
        @user.seller_profile.update!(SellerProfile::DEFAULT_THEME)

        expect(presenter.download_page_with_content_props[:custom_styles]).to be_nil
      end

      it "is nil inside the mobile app, which keeps its own look" do
        Feature.activate_user(:download_page_store_theme, @user)

        expect(presenter.download_page_with_content_props(is_mobile_app_web_view: true)[:custom_styles]).to be_nil
      end

      it "uses the theme of the post's seller for a post that belongs to no product" do
        Feature.activate_user(:download_page_store_theme, @user)
        post = create(:audience_installment, seller: @user)
        create(:product_file, link: nil, installment: post)
        url_redirect = create(:installment_url_redirect, installment: post, purchase: nil, link: nil)

        styles = described_class.new(url_redirect:).download_page_with_content_props[:custom_styles]
        expect(styles).to eq(@user.reload.seller_profile.custom_styles_with_visible_indicator)
      end
    end

    # The download page shows its "Generate invoice" link off this flag, and the whole point of
    # the flag is to match the receipt's own gate rather than inventing a second rule. A free
    # purchase has no amount to invoice, so offering the link would send the buyer to a page
    # that cannot render anything.
    describe "has_invoice" do
      it "is true for a paid purchase" do
        instance = described_class.new(url_redirect: @url_redirect, logged_in_user: nil)
        expect(instance.download_page_with_content_props[:purchase][:has_invoice]).to be(true)
      end

      it "is false for a free purchase" do
        product = create(:product, user: @user, price_cents: 0)
        purchase = create(:free_purchase, link: product)
        url_redirect = create(:url_redirect, purchase:, link: product)

        instance = described_class.new(url_redirect:, logged_in_user: nil)
        expect(instance.download_page_with_content_props[:purchase][:has_invoice]).to be(false)
      end

      it "tracks the purchase's own has_invoice? rather than duplicating its logic" do
        instance = described_class.new(url_redirect: @url_redirect, logged_in_user: nil)
        expect(instance.download_page_with_content_props[:purchase][:has_invoice])
          .to eq(@purchase.has_invoice?)
      end

      # A bundle gives the buyer one $0 access purchase per product in it, and the money sits on
      # the bundle purchase. The page sends both the receipt and the invoice links to that paid
      # parent, so the flag has to be answered from the parent too — reading the free child would
      # hide the link from every paid bundle buyer.
      it "is true for bundle content when the bundle purchase itself was paid" do
        child_purchase = create(:free_purchase, link: @product, is_bundle_product_purchase: true)
        bundle_purchase = create(:purchase, link: @product, seller: @user, email: child_purchase.email)
        create(:bundle_product_purchase, product_purchase: child_purchase, bundle_purchase:)
        url_redirect = create(:url_redirect, purchase: child_purchase, link: @product)

        instance = described_class.new(url_redirect:, logged_in_user: nil)
        props = instance.download_page_with_content_props[:purchase]

        expect(child_purchase.has_invoice?).to be(false)
        expect(props[:receipt_purchase_id]).to eq(bundle_purchase.external_id)
        expect(props[:has_invoice]).to be(true)
      end

      it "is false for bundle content when the bundle purchase was free" do
        child_purchase = create(:free_purchase, link: @product, is_bundle_product_purchase: true)
        bundle_purchase = create(:free_purchase, link: @product, email: child_purchase.email)
        create(:bundle_product_purchase, product_purchase: child_purchase, bundle_purchase:)
        url_redirect = create(:url_redirect, purchase: child_purchase, link: @product)

        instance = described_class.new(url_redirect:, logged_in_user: nil)
        expect(instance.download_page_with_content_props[:purchase][:has_invoice]).to be(false)
      end
    end

    describe "receipt_purchase_id on a membership" do
      # Every row on a real membership carries the same buyer email; the factory would otherwise
      # generate a distinct one per purchase, which `receipt_purchase` treats as a reassignment.
      def membership_with_charge(original_email: "buyer@example.com", charge_email: "buyer@example.com", charge_attrs: {})
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        original = create(:membership_purchase, link: product, subscription:,
                                                is_original_subscription_purchase: true,
                                                succeeded_at: 2.months.ago,
                                                email: original_email)
        charge = create(:membership_purchase, link: product, subscription:, is_original_subscription_purchase: false,
                                              succeeded_at: 1.month.ago,
                                              email: charge_email,
                                              **charge_attrs)
        [original, charge, create(:url_redirect, purchase: original, link: product)]
      end

      it "points at the latest successful charge, not the sign-up purchase" do
        original, charge, url_redirect = membership_with_charge

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:id]).to eq(original.external_id)
        expect(props[:receipt_purchase_id]).to eq(charge.external_id)
      end

      it "orders by succeeded_at rather than by insertion order" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        email = "buyer@example.com"
        original = create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: true, succeeded_at: 2.months.ago)
        newest = create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: false, succeeded_at: 1.month.ago)
        create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: false, succeeded_at: 6.weeks.ago)
        url_redirect = create(:url_redirect, purchase: original, link: product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(newest.external_id)
      end

      it "skips a latest charge that was fully refunded" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        email = "buyer@example.com"
        original = create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: true, succeeded_at: 3.months.ago)
        earlier = create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: false, succeeded_at: 2.months.ago)
        create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: false, succeeded_at: 1.month.ago, stripe_refunded: true)
        url_redirect = create(:url_redirect, purchase: original, link: product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(earlier.external_id)
      end

      it "skips a latest charge that was charged back" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        email = "buyer@example.com"
        original = create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: true, succeeded_at: 3.months.ago)
        earlier = create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: false, succeeded_at: 2.months.ago)
        create(:membership_purchase, link: product, subscription:, email:, is_original_subscription_purchase: false, succeeded_at: 1.month.ago, chargeback_date: 1.week.ago)
        url_redirect = create(:url_redirect, purchase: original, link: product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(earlier.external_id)
      end

      it "points at a charge that shares the buyer's email" do
        _original, charge, url_redirect = membership_with_charge(original_email: "buyer@example.com", charge_email: "buyer@example.com")

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(charge.external_id)
        expect(charge.email).to eq(props[:email])
      end

      it "stays on the sign-up purchase when a charge carries a different email" do
        original, charge, url_redirect = membership_with_charge(original_email: "new@example.com", charge_email: "old@example.com")

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(original.external_id)
        expect(props[:receipt_purchase_id]).not_to eq(charge.external_id)
        expect(props[:email]).to eq("new@example.com")
      end

      it "stays on the product purchase when a bundle parent carries a different email" do
        child_purchase = create(:free_purchase, link: @product, is_bundle_product_purchase: true, email: "new@example.com")
        bundle_purchase = create(:purchase, link: @product, seller: @user, email: "old@example.com")
        create(:bundle_product_purchase, product_purchase: child_purchase, bundle_purchase:)
        url_redirect = create(:url_redirect, purchase: child_purchase, link: @product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(child_purchase.external_id)
        expect(props[:email]).to eq("new@example.com")
      end

      it "omits the buyer's email while email confirmation is pending" do
        _original, _charge, url_redirect = membership_with_charge

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_without_content_props(
          content_unavailability_reason_code: UrlRedirectPresenter::CONTENT_UNAVAILABILITY_REASON_CODES[:email_confirmation_required]
        )[:purchase]

        expect(props[:email]).to be_nil
      end

      it "falls back to the purchase itself when the membership has no successful charge yet" do
        original = create(:free_trial_membership_purchase)
        url_redirect = create(:url_redirect, purchase: original, link: original.link)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(original.external_id)
      end

      it "keeps a gifted membership on the giftee's own purchase rather than the gifter's charge" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        gifter = create(:membership_purchase, link: product, subscription:,
                                              is_original_subscription_purchase: true, is_gift_sender_purchase: true,
                                              email: "gifter@example.com", succeeded_at: 1.month.ago)
        giftee = create(:purchase, :gift_receiver, link: product, subscription:, email: "giftee@example.com", price_cents: 0)
        url_redirect = create(:url_redirect, purchase: giftee, link: product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(gifter.purchase_state).to eq("successful")
        expect(props[:receipt_purchase_id]).to eq(giftee.external_id)
        expect(props[:email]).to eq("giftee@example.com")
      end

      it "never resolves to the gifter's purchase, even when it carries the giftee's email" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        gifter = create(:membership_purchase, link: product, subscription:,
                                              is_original_subscription_purchase: true, is_gift_sender_purchase: true,
                                              email: "giftee@example.com", succeeded_at: 1.month.ago)
        giftee = create(:purchase, :gift_receiver, link: product, subscription:, email: "giftee@example.com", price_cents: 0)
        url_redirect = create(:url_redirect, purchase: giftee, link: product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(giftee.external_id)
        expect(props[:receipt_purchase_id]).not_to eq(gifter.external_id)
      end

      it "points a renewed gifted membership at the giftee's own renewal charge" do
        product = create(:membership_product)
        subscription = create(:subscription, link: product)
        create(:membership_purchase, link: product, subscription:,
                                     is_original_subscription_purchase: true, is_gift_sender_purchase: true,
                                     email: "gifter@example.com", succeeded_at: 2.months.ago)
        giftee = create(:purchase, :gift_receiver, link: product, subscription:, email: "giftee@example.com", price_cents: 0)
        renewal = create(:membership_purchase, link: product, subscription:,
                                               is_original_subscription_purchase: false,
                                               email: "giftee@example.com", succeeded_at: 1.day.ago)
        url_redirect = create(:url_redirect, purchase: giftee, link: product)

        props = described_class.new(url_redirect:, logged_in_user: nil).download_page_with_content_props[:purchase]

        expect(props[:receipt_purchase_id]).to eq(renewal.external_id)
        expect(props[:email]).to eq("giftee@example.com")
      end
    end

    it "does not include a creator byline in props" do
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

      expect(instance.download_page_with_content_props).not_to have_key(:creator)
    end

    it "includes 'custom_receipt' in props" do
      @product.update!(custom_receipt: "Lorem ipsum <b>dolor</b> sit amet https://example.com")
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)
      expect(instance.download_page_with_content_props[:content][:custom_receipt]).to be_nil
    end

    it "includes 'last_content_page_id' in props" do
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)
      expect(instance.download_page_with_content_props[:content][:last_content_page_id]).to be_nil

      @purchase.update!(last_content_page_id: "page_abc123")
      expect(instance.download_page_with_content_props[:content][:last_content_page_id]).to eq("page_abc123")
    end

    it "round-trips the per-folder 'expandedByDefault' attribute through rich content in props" do
      product_content = [
        {
          "type" => "fileEmbedGroup",
          "attrs" => { "uid" => "folder-uid-1", "name" => "GOYOW", "expandedByDefault" => true },
          "content" => [],
        },
      ]
      rich_content = create(:rich_content, entity: @product, title: "Page title", description: product_content)
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

      pages = instance.download_page_with_content_props[:content][:rich_content_pages]
      expect(pages.first[:id]).to eq(rich_content.external_id)
      folder_node = pages.first[:description][:content].first
      expect(folder_node["attrs"]).to eq("uid" => "folder-uid-1", "name" => "GOYOW", "expandedByDefault" => true)
    end

    it "includes 'discord' in props" do
      integration = create(:discord_integration)
      @product.active_integrations << integration
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)
      expect(instance.download_page_with_content_props[:content][:discord]).to eq(connected: false)

      create(:discord_purchase_integration, integration:, purchase: @purchase)
      expect(instance.download_page_with_content_props[:content][:discord]).to eq(connected: true)
    end

    it "includes 'download_all_button' in props for installments with files, before any ZIP exists" do
      freeze_time do
        installment = create(:installment, link: @product)

        url_redirect = create(:url_redirect, installment:)
        instance = described_class.new(url_redirect:, logged_in_user: @user)
        expect(instance.download_page_with_content_props[:content][:download_all_button]).to be_nil

        file1 = create(:readable_document, link: nil, installment:)
        file2 = create(:streamable_video, link: nil, installment:)
        installment.product_files = [file1, file2]
        installment.save!

        url_redirect = create(:url_redirect, installment:)
        instance = described_class.new(url_redirect:, logged_in_user: @user)

        expect(installment.product_files_archives).to be_empty
        expect(instance.download_page_with_content_props[:content][:download_all_button]).to eq(
          name: installment.name,
        )
      end
    end

    it "returns nil for `download_all_button` when an installment's files cannot be zipped" do
      installment = create(:installment, link: @product)
      create(:streamable_video, link: nil, installment:, stream_only: true)

      instance = described_class.new(url_redirect: create(:url_redirect, installment:), logged_in_user: @user)
      expect(instance.download_page_with_content_props[:content][:download_all_button]).to be_nil
    end

    it "returns nil for `download_all_button` when the URL redirect is not for an installment" do
      file1 = create(:readable_document)
      file2 = create(:streamable_video)
      @product.product_files = [file1, file2]
      @product.product_files_archives.create!(product_files: @product.product_files, folder_id: SecureRandom.uuid, product_files_archive_state: "ready")

      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)
      expect(instance.download_page_with_content_props[:content][:download_all_button]).to be_nil
    end

    describe "the page of a bundle with its own files" do
      let(:buyer) { create(:user) }
      let(:bundle) { create(:product, :bundle) }
      let(:purchase) { create(:purchase, link: bundle, purchaser: buyer) }

      before do
        create(:product_file, link: bundle)
        Feature.activate_user(:bundle_pages, bundle.user)
        purchase.create_artifacts_and_send_receipt!
      end

      def content_props(url_redirect = purchase.url_redirect)
        described_class.new(url_redirect:, logged_in_user: buyer).download_page_with_content_props[:content]
      end

      it "has the products and one button for the ZIP of everything" do
        expect(content_props[:is_bundle_page]).to eq(true)
        expect(content_props[:bundle_products].map { _1[:name] }).to match_array(["Bundle Product 1", "Bundle Product 2"])
        expect(content_props[:download_all_button]).to eq(name: "Bundle")
      end

      it "lists the products in the order the seller gave them" do
        bundle.bundle_products.each_with_index { |bundle_product, i| bundle_product.update!(position: 1 - i) }

        expect(content_props[:bundle_products].map { _1[:name] }).to eq(["Bundle Product 2", "Bundle Product 1"])
      end

      it "gives the mobile app the ID it needs to open each product" do
        expect(content_props[:bundle_products].map { _1[:url_redirect_external_id] })
          .to match_array(purchase.product_purchases.map { _1.url_redirect.external_id })
      end

      it "leaves the button out when the files are too large for a ZIP" do
        bundle.product_files.sole.update!(size: UpdateProductFilesArchiveWorker::BUNDLE_ARCHIVE_FILE_SIZE_LIMIT + 1)

        expect(content_props[:download_all_button]).to be_nil
        expect(content_props[:content_items].size).to eq(1)
      end

      it "is not the page of a post sent to the bundle's buyers" do
        post = create(:published_installment, link: bundle)
        create(:product_file, link: nil, installment: post)

        props = content_props(create(:url_redirect, installment: post, purchase:, link: bundle))
        expect(props[:is_bundle_page]).to eq(false)
        expect(props[:bundle_products]).to be_empty
        expect(props[:download_all_button]).to eq(name: post.name)
      end
    end

    it "includes 'membership' in props" do
      product = create(:membership_product)
      subscription = create(:subscription, link: product)
      purchase = create(:purchase, link: product, email: subscription.user.email, is_original_subscription_purchase: true, subscription:, created_at: 2.days.ago)
      url_redirect = create(:url_redirect, purchase:, link: product)

      instance = described_class.new(url_redirect:, logged_in_user: @user)
      expect(instance.download_page_with_content_props[:purchase][:membership]).to eq(
        has_active_subscription: true,
        subscription_id: subscription.external_id,
        is_subscription_ended: false,
        is_installment_plan_completed: false,
        is_subscription_cancelled_or_failed: false,
        is_alive_or_restartable: true,
        in_free_trial: false,
        is_installment_plan: false,
      )
    end

    it "includes the bundle's installment plan for an included product, so its buyer can restart it" do
      purchase = create(:installment_plan_purchase, link: create(:product, :bundle, :with_installment_plan))
      purchase.create_artifacts_and_send_receipt!
      purchase.subscription.unsubscribe_and_fail!

      instance = described_class.new(url_redirect: purchase.product_purchases.first.url_redirect, logged_in_user: @user)
      expect(instance.download_page_without_content_props[:purchase][:membership]).to include(
        subscription_id: purchase.subscription.external_id,
        has_active_subscription: false,
        is_alive_or_restartable: true,
        is_installment_plan: true,
      )
    end

    it "includes rich content in props" do
      product_content = [{ "content" => [{ "type" => "text", "text" => "Hello" }], "type" => "paragraph" }]
      rich_content = create(:rich_content, entity: @product, title: "Page title", description: product_content)
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

      @props[:content][:rich_content_pages] = [{ id: rich_content.external_id, page_id: rich_content.external_id, variant_id: nil, title: "Page title", description: { content: product_content, type: "doc" }, updated_at: rich_content.updated_at }]
      expect(instance.download_page_with_content_props).to eq(@props)
    end

    it "tells the download page which content pages are grids" do
      create(:rich_content, entity: @product, title: "Files", layout: "grid", position: 0)
      create(:rich_content, entity: @product, title: "Notes", position: 1)
      instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

      grid_page, list_page = instance.download_page_with_content_props[:content][:rich_content_pages]

      expect(grid_page).to include(title: "Files", layout: "grid")
      expect(list_page).to include(title: "Notes")
      expect(list_page).not_to have_key(:layout)
    end

    describe "'posts' in props" do
      context "when rich content is present" do
        context "when rich content contains a 'posts' embed" do
          before do
            create(:rich_content, entity: @product, title: "Page title", description: [{ "type" => "posts" }])
          end

          it "includes 'posts' in props" do
            instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

            expect(instance.download_page_with_content_props.dig(:content, :posts).size).to eq(1)
          end
        end

        context "when rich content does not contain a 'posts' embed" do
          before do
            create(:rich_content, entity: @product, title: "Page title", description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] }])
          end

          it "include empty 'posts' in props" do
            instance = described_class.new(url_redirect: @url_redirect, logged_in_user: @user)

            expect(instance.download_page_with_content_props[:content][:posts].size).to eq(0)
          end
        end
      end

      it "includes 'posts' in props for an installment URL redirect" do
        original_purchase = create(:membership_purchase, purchaser: @user, email: @user.email, is_archived_original_subscription_purchase: true)
        updated_original_purchase = create(:membership_purchase, purchaser: @user, email: @user.email, purchase_state: "not_charged", subscription: original_purchase.subscription, link: original_purchase.link)
        post = create(:installment, link: original_purchase.link, published_at: 1.day.ago)
        create(:creator_contacting_customers_email_info_sent, purchase: updated_original_purchase, installment: post)
        url_redirect = create(:url_redirect, purchase: original_purchase)
        instance = described_class.new(url_redirect: url_redirect, logged_in_user: @user)

        expect(instance.download_page_with_content_props[:content][:posts].sole[:id]).to eq(post.external_id)
      end
    end

    it "includes license in props" do
      product = create(:membership_product, is_licensed: true)
      purchase = create(:membership_purchase, :with_license, link: product)
      url_redirect = create(:url_redirect, purchase:)
      instance = described_class.new(url_redirect:, logged_in_user: @user)

      expect(instance.download_page_with_content_props[:content][:license]).to eq({ license_key: purchase.license_key, is_multiseat_license: false, seats: 1 })
    end

    describe "video_transcoding_info" do
      let(:logged_in_user) { @user }
      let(:presenter) { described_class.new(url_redirect: @url_redirect, logged_in_user:) }

      context "when rich content is not present" do
        it "returns nil" do
          expect(presenter.download_page_with_content_props[:content][:video_transcoding_info]).to be_nil
        end
      end

      context "when rich content does not contain any video embeds" do
        before do
          file = create(:readable_document, link: @product)
          product_content = [
            { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] },
            { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } }
          ]
          create(:rich_content, entity: @product, description: product_content)
        end

        it "returns nil" do
          expect(presenter.download_page_with_content_props[:content][:video_transcoding_info]).to be_nil
        end
      end

      context "when the rich content contains video embeds" do
        let(:video1) { create(:streamable_video, link: @product) }
        let(:video2) { create(:streamable_video, link: @product) }

        before do
          product_content = [
            { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] },
            { "type" => "fileEmbed", "attrs" => { "id" => video1.external_id, "uid" => SecureRandom.uuid } },
            { "type" => "fileEmbed", "attrs" => { "id" => video2.external_id, "uid" => SecureRandom.uuid } }
          ]
          create(:rich_content, entity: @product, description: product_content)
        end

        it "hides the download notice from a guest for a product without a seller" do
          @product.update_column(:user_id, nil)

          props = described_class.new(url_redirect: @url_redirect.reload, logged_in_user: nil).download_page_with_content_props
          expect(props[:content][:video_transcoding_info]).to be_nil
        end

        context "when logged in user is not the seller" do
          let(:logged_in_user) { create(:user) }

          it "returns nil" do
            expect(presenter.download_page_with_content_props[:content][:video_transcoding_info]).to be_nil
          end
        end

        context "when all videos are transcoded" do
          before do
            create(:transcoded_video, streamable: video1, is_hls: true)
            create(:transcoded_video, streamable: video2, is_hls: true)
          end

          it "returns nil" do
            expect(presenter.download_page_with_content_props[:content][:video_transcoding_info]).to be_nil
          end
        end

        context "when all videos are not transcoded" do
          before do
            create(:transcoded_video, streamable: video1, is_hls: true)
          end

          context "when videos are set to transcode on first sale" do
            before do
              @product.update!(transcode_videos_on_purchase: true)
            end

            it "returns the video transcoding info" do
              expect(presenter.download_page_with_content_props[:content][:video_transcoding_info]).to eq(transcode_on_first_sale: true)
            end
          end

          context "when videos are not set to transcode on first sale" do
            it "returns the video transcoding info" do
              expect(presenter.download_page_with_content_props[:content][:video_transcoding_info]).to eq(transcode_on_first_sale: false)
            end
          end
        end
      end
    end

    context "when associated with a completed commission", :vcr do
      let(:commission) { create(:commission, status: Commission::STATUS_COMPLETED) }
      let(:presenter) { described_class.new(url_redirect: commission.deposit_purchase.url_redirect) }

      before do
        commission.files.attach(file_fixture("smilie.png"))
        commission.files.attach(file_fixture("test.pdf"))
        commission.deposit_purchase.create_url_redirect!
      end

      it "includes commission files in the rich content json" do
        expect(presenter.download_page_with_content_props[:content][:content_items]).to contain_exactly(
          {
            type: "file",
            file_name: "smilie",
            description: nil,
            extension: "PNG",
            file_size: 100406,
            pagelength: nil,
            duration: nil,
            id: commission.files.first.signed_id,
            download_url: commission.files.first.blob.url,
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
            height: nil
          },
          {
            type: "file",
            file_name: "test",
            description: nil,
            extension: "PDF",
            file_size: 8278,
            pagelength: nil,
            duration: nil,
            id: commission.files.second.signed_id,
            download_url: commission.files.second.blob.url,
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
            height: nil
          }
        )
      end

      it "exposes the deliverables separately for the first-page Downloads section" do
        content = presenter.download_page_with_content_props[:content]

        expect(content[:commission_deliverables].map { |f| f[:id] }).to eq(commission.files.map(&:signed_id))
      end

      context "when the commission is not completed" do
        before { commission.update(status: Commission::STATUS_IN_PROGRESS) }

        it "does not include commission files" do
          expect(presenter.download_page_with_content_props[:content][:content_items]).to eq([])
          expect(presenter.download_page_with_content_props[:content]).not_to have_key(:commission_deliverables)
        end
      end
    end

    context "community_chat_url prop" do
      let(:product) { create(:product) }
      let(:purchase) { create(:purchase, link: product, purchaser: @user) }
      let(:url_redirect) { create(:url_redirect, purchase:) }
      let(:presenter) { described_class.new(url_redirect:, logged_in_user: @user) }

      it "returns nil when purchase is not present" do
        url_redirect = create(:url_redirect, purchase: nil)
        presenter = described_class.new(url_redirect:, logged_in_user: @user)
        expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to be_nil
      end

      context "when community chat is available" do
        it "returns nil when community chat is not enabled for product" do
          expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to be_nil
        end

        context "when community chat is enabled for product" do
          before do
            product.update!(community_chat_enabled: true)
          end

          it "returns nil when product has no active community" do
            expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to be_nil
          end

          it "returns nil when purchase has no purchaser_id" do
            purchase.update!(purchaser_id: nil)
            expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to be_nil
          end

          it "returns community path when product has an active community" do
            community = create(:community, seller: product.user, resource: product)
            expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to eq(community_path(product.user.external_id, community.external_id))
          end

          context "when user is not logged in" do
            let(:presenter) { described_class.new(url_redirect:, logged_in_user: nil) }

            it "returns login path with next parameter when user is not logged in" do
              community = create(:community, seller: product.user, resource: product)
              expected_path = login_path(email: purchase.email, next: community_path(product.user.external_id, community.external_id))
              expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to eq(expected_path)
            end
          end

          context "when purchase has no purchaser_id" do
            before do
              purchase.update!(purchaser_id: nil)
            end

            it "returns signup path with next parameter" do
              community = create(:community, seller: product.user, resource: product)
              expected_path = signup_path(email: purchase.email, next: community_path(product.user.external_id, community.external_id))
              expect(presenter.download_page_with_content_props[:content][:community_chat_url]).to eq(expected_path)
            end
          end
        end
      end
    end
  end

  describe "#download_page_without_content_props" do
    before do
      @user = create(:user, name: "John Doe", disable_reviews_after_year: true)
      @product = create(:membership_product, user: @user)
      @subscription = create(:subscription, link: @product)
      @purchase = create(:purchase, link: @product, price_cents: 1_499, email: @subscription.user.email, is_original_subscription_purchase: true, subscription: @subscription, created_at: 2.days.ago)
      @url_redirect = create(:url_redirect, purchase: @purchase, link: @product)
      @custom_field = create(:custom_field, products: [@product], field_type: CustomField::TYPE_TEXT, is_post_purchase: true)
      @file_custom_field = create(:custom_field, products: [@product], field_type: CustomField::TYPE_FILE, is_post_purchase: true)
      @purchase.purchase_custom_fields << PurchaseCustomField.build_from_custom_field(custom_field: @custom_field, value: "Hello")
      file_custom_field = PurchaseCustomField.build_from_custom_field(custom_field: @file_custom_field, value: nil)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      file_custom_field.files.attach(blob)
      @purchase.purchase_custom_fields << file_custom_field
    end

    it "returns the correct props" do
      expect(described_class.new(url_redirect: @url_redirect, logged_in_user: @user).download_page_without_content_props).to eq(
        terms_page_url: HomePageLinkService.terms,
        token: @url_redirect.token,
        redirect_id: @url_redirect.external_id,
        purchase: {
          id: @purchase.external_id,
          receipt_purchase_id: @purchase.external_id,
          created_at: @purchase.created_at,
          email: @purchase.email,
          free: false,
          seller_name: @purchase.seller.name_or_username,
          email_digest: @purchase.email_digest,
          is_archived: false,
          has_invoice: true,
          product_id: @product.external_id,
          product_name: @product.name,
          variant_id: nil,
          product_permalink: @product.unique_permalink,
          product_long_url: @product.long_url,
          allows_review: true,
          product_available: true,
          disable_reviews_after_year: true,
          review: nil,
          review_account_name: nil,
          membership: {
            has_active_subscription: true,
            subscription_id: @subscription.external_id,
            is_subscription_ended: false,
            is_installment_plan_completed: false,
            is_subscription_cancelled_or_failed: false,
            is_alive_or_restartable: true,
            in_free_trial: false,
            is_installment_plan: false,
          },
          purchase_custom_fields: [
            {
              type: "shortAnswer",
              custom_field_id: @custom_field.external_id,
              value: "Hello",
            },
            {
              custom_field_id: @file_custom_field.external_id,
              type: "fileUpload",
              files: [
                {
                  name: "smilie",
                  size: 100_406,
                  extension: "PNG"
                }
              ]
            }
          ],
          call: nil,
        },
      )
    end

    context "when the purchase is a call purchase" do
      let!(:call) { create(:call) }

      before { call.purchase.create_url_redirect! }

      it "includes the call in the props" do
        expect(described_class.new(url_redirect: call.purchase.url_redirect).download_page_without_content_props[:purchase][:call]).to eq(
          {
            url: "https://zoom.us/j/gmrd",
            start_time: call.start_time,
            end_time: call.end_time,
          }
        )
      end

      context "when the call has no url" do
        before { call.update!(call_url: nil) }

        it "does not include the url in the props" do
          expect(described_class.new(url_redirect: call.purchase.url_redirect).download_page_without_content_props[:purchase][:call][:url]).to be_nil
        end
      end
    end

    it "does not include purchase email when the email confirmation is required" do
      props = described_class.new(url_redirect: @url_redirect, logged_in_user: @user).download_page_without_content_props(content_unavailability_reason_code: UrlRedirectPresenter::CONTENT_UNAVAILABILITY_REASON_CODES[:email_confirmation_required])

      expect(props[:purchase]).to include(email: nil)
    end

    it "does not include 'installment' or 'creator' in props" do
      installment = create(:workflow_installment, name: "Thank you for the purchase!", link: nil, seller: @user)
      installment.product_files = [create(:product_file, link: nil, installment:)]
      url_redirect = create(:installment_url_redirect, installment:)

      props = described_class.new(url_redirect:, logged_in_user: @user).download_page_without_content_props

      expect(props).not_to have_key(:installment)
      expect(props).not_to have_key(:creator)
    end

    context "with completed installment plan" do
      it "marks installment plan as completed when all installments are completed" do
        purchase = create(:installment_plan_purchase)
        subscription = purchase.subscription
        product = subscription.link

        subscription.update_columns(charge_occurrence_count: product.installment_plan.number_of_installments)

        (product.installment_plan.number_of_installments - 1).times do
          create(:purchase, link: product, subscription: subscription, purchaser: subscription.user)
        end

        url_redirect = create(:url_redirect, purchase: purchase)
        props = described_class.new(url_redirect:, logged_in_user: subscription.user).download_page_without_content_props

        expect(props[:purchase][:membership][:is_installment_plan_completed]).to eq(true)
        expect(props[:purchase][:membership][:is_subscription_ended]).to eq(false)
      end

      it "does not mark installment plan as completed when installments are incomplete" do
        purchase = create(:installment_plan_purchase)
        subscription = purchase.subscription
        product = subscription.link

        subscription.update_columns(charge_occurrence_count: product.installment_plan.number_of_installments - 1)

        url_redirect = create(:url_redirect, purchase: purchase)
        props = described_class.new(url_redirect:, logged_in_user: subscription.user).download_page_without_content_props

        expect(props[:purchase][:membership][:is_installment_plan_completed]).to eq(false)
        expect(props[:purchase][:membership][:is_subscription_ended]).to eq(false)
      end
    end
  end

  describe "#stream_page_props" do
    let(:product) { create(:product) }
    let(:video_file) { create(:streamable_video, link: product) }
    let(:purchase) { create(:purchase, link: product) }
    let(:url_redirect) { create(:url_redirect, purchase:, link: product) }

    before do
      allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
      stub_const("UrlRedirect::GUID_GETTER_FROM_S3_URL_REGEX", /(specs)/)
    end

    it "hides the seller notice from a guest for a product without a seller" do
      video_file
      url_redirect
      product.update_column(:user_id, nil)

      props = described_class.new(url_redirect: url_redirect.reload, logged_in_user: nil).stream_page_props(product_file: video_file)
      expect(props[:should_show_transcoding_notice]).to eq(false)
    end

    it "returns props for the stream page" do
      presenter = described_class.new(url_redirect:, logged_in_user: nil)
      props = presenter.stream_page_props(product_file: video_file)

      expect(props[:playlist]).to be_an(Array)
      expect(props[:playlist].first[:sources]).to be_present
      expect(props[:index_to_play]).to eq(0)
      expect(props[:url_redirect_id]).to eq(url_redirect.external_id)
      expect(props[:purchase_id]).to eq(purchase.external_id)
      expect(props[:should_show_transcoding_notice]).to eq(false)
      expect(props[:transcode_on_first_sale]).to eq(false)
    end

    it "says whether the seller lets videos be cast, with the token the cast source route takes" do
      presenter = described_class.new(url_redirect:, logged_in_user: nil)

      expect(presenter.stream_page_props(product_file: video_file)).to include(video_casting_enabled: false, token: url_redirect.token)
      Feature.activate_user(:video_casting, product.user)
      expect(presenter.stream_page_props(product_file: video_file)[:video_casting_enabled]).to eq(true)
    end

    it "returns nil for purchase_id when purchase is not present" do
      url_redirect_without_purchase = create(:url_redirect, purchase: nil, link: product)
      presenter = described_class.new(url_redirect: url_redirect_without_purchase, logged_in_user: nil)
      props = presenter.stream_page_props(product_file: video_file)

      expect(props[:purchase_id]).to be_nil
    end

    context "when logged in user is the seller" do
      let(:seller) { product.user }

      it "shows transcoding notice when videos are not transcoded" do
        presenter = described_class.new(url_redirect:, logged_in_user: seller)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:should_show_transcoding_notice]).to eq(true)
      end

      it "does not show transcoding notice when videos are transcoded" do
        create(:transcoded_video, streamable: video_file, is_hls: true)
        presenter = described_class.new(url_redirect:, logged_in_user: seller)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:should_show_transcoding_notice]).to eq(false)
      end
    end

    context "when logged in user is not the seller" do
      let(:other_user) { create(:user) }

      it "does not show transcoding notice" do
        presenter = described_class.new(url_redirect:, logged_in_user: other_user)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:should_show_transcoding_notice]).to eq(false)
      end
    end

    context "transcode_on_first_sale" do
      it "returns true when product has transcode_videos_on_purchase enabled" do
        product.update!(transcode_videos_on_purchase: true)
        presenter = described_class.new(url_redirect:, logged_in_user: nil)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:transcode_on_first_sale]).to eq(true)
      end

      it "returns false when product does not have transcode_videos_on_purchase enabled" do
        presenter = described_class.new(url_redirect:, logged_in_user: nil)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:transcode_on_first_sale]).to eq(false)
      end
    end

    context "with multiple video files" do
      let(:video_file_2) { create(:streamable_video, link: product, display_name: "Second Video") }

      before do
        product.product_files << video_file_2
      end

      it "returns index_to_play for the requested product file" do
        presenter = described_class.new(url_redirect:, logged_in_user: nil)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:playlist][props[:index_to_play]][:external_id]).to eq(video_file.external_id)
      end

      it "includes all video files in the playlist" do
        presenter = described_class.new(url_redirect:, logged_in_user: nil)
        props = presenter.stream_page_props(product_file: video_file)

        expect(props[:playlist].size).to eq(2)
      end
    end
  end

  describe "#read_page_props" do
    it "returns all necessary props for the PDF reader page" do
      product = create(:product_with_pdf_file)
      purchase = create(:purchase, link: product, purchaser: create(:user))
      url_redirect = create(:url_redirect, purchase:)
      product_file = product.product_files.first
      read_url = "https://example.com/read/test.pdf"
      title = "Test PDF Title"

      props = described_class.new(url_redirect:, logged_in_user: purchase.purchaser).read_page_props(
        product_file:,
        read_url:,
        title:,
      )

      expect(props).to eq(
        read_id: product_file.external_id,
        url: read_url,
        url_redirect_id: url_redirect.external_id,
        purchase_id: purchase.external_id,
        product_file_id: product_file.external_id,
        latest_media_location: nil,
        title:,
        file_type: "pdf",
      )
    end

    it "adds the reader controls only when the seller has the feature, and limits only while downloads are off" do
      product = create(:product)
      product_file = create(:readable_document, link: product, stream_only: true, copy_word_limit: 200, print_limit: "none")
      purchase = create(:free_purchase, link: product, purchaser: create(:user))
      url_redirect = create(:url_redirect, purchase:)
      presenter = described_class.new(url_redirect:, logged_in_user: purchase.purchaser)
      props = -> { presenter.read_page_props(product_file:, read_url: "https://example.com/read/test.pdf", title: "Title") }

      expect(props.call.keys).not_to include(:continuous_scroll_enabled, :copy_word_limit, :print_limit)

      Feature.activate_user(:pdf_reader_controls, product.user)
      expect(props.call).to include(continuous_scroll_enabled: true, copy_word_limit: 200, print_limit: "none")

      product_file.stream_only = false
      expect(props.call).to include(continuous_scroll_enabled: true)
      expect(props.call.keys).not_to include(:copy_word_limit, :print_limit)
    end

    it "returns file_type epub for an EPUB file" do
      product = create(:product)
      product_file = create(:epub_product_file, link: product)
      purchase = create(:purchase, link: product, purchaser: create(:user))
      url_redirect = create(:url_redirect, purchase:)

      props = described_class.new(url_redirect:, logged_in_user: purchase.purchaser).read_page_props(
        product_file:,
        read_url: "https://example.com/read/test.epub",
        title: "Test EPUB",
      )

      expect(props[:file_type]).to eq("epub")
    end

    it "includes latest_media_location when available" do
      product = create(:product_with_pdf_file)
      purchase = create(:purchase, link: product, purchaser: create(:user))
      url_redirect = create(:url_redirect, purchase:)
      product_file = product.product_files.first
      media_location = create(:media_location, url_redirect_id: url_redirect.id, purchase_id: purchase.id,
                                               product_file_id: product_file.id, product_id: product.id, location: 5)

      props = described_class.new(url_redirect:, logged_in_user: purchase.purchaser).read_page_props(
        product_file:,
        read_url: "https://example.com/read/test.pdf",
        title: "Test PDF",
      )

      expect(props[:latest_media_location]).to eq(media_location.as_json)
    end

    it "returns nil for purchase_id when there is no purchase" do
      creator = create(:user)
      post = create(:follower_installment, seller: creator)
      url_redirect = create(:installment_url_redirect, installment: post)
      product_file = post.product_files.first

      props = described_class.new(url_redirect:, logged_in_user: nil).read_page_props(
        product_file:,
        read_url: "https://example.com/read/test.pdf",
        title: "Test PDF",
      )

      expect(props[:purchase_id]).to be_nil
    end
  end
end
