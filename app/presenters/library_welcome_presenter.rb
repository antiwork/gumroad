# frozen_string_literal: true

class LibraryWelcomePresenter
  MAX_PRODUCTS = 6

  def initialize(user)
    @user = user
  end

  def products
    purchases = @user.purchases.visible_in_library.order(id: :desc).limit(MAX_PRODUCTS).includes(
      link: {
        display_asset_previews: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
        thumbnail_alive: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
      }
    )
    purchases.map do |purchase|
      {
        id: purchase.external_id,
        thumbnail_url: purchase.link.thumbnail_or_cover_url,
        native_type: purchase.link.native_type,
      }
    end
  end

  # False while AttachPastPurchasesToUserWorker still has purchases to attach to the account. It
  # never attaches a locked one.
  def ready?
    Purchase.visible_in_library.not_is_reassignment_locked.where(email: @user.email, purchaser_id: nil).none?
  end
end
