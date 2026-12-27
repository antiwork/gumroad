# frozen_string_literal: true

# The receipt and invoice pages open for anyone who has the purchase ID and its email. The previous owner of a
# transferred purchase has both, so there the new owner has to be logged in. The seller can still open their sale.
module TransferredPurchaseAccess
  TRANSFERRED_PURCHASE_ALERT = "This product was transferred to another account. Please log in to that account to use it."

  private
    def transferred_away?(purchase)
      purchase.transferred_to_another_user?(logged_in_user) &&
        !logged_in_user&.is_team_member? && current_seller != purchase.seller
    end

    def deny_transferred_purchase(page_path:, confirm_path:)
      return redirect_to confirm_path, alert: TRANSFERRED_PURCHASE_ALERT, status: :see_other if logged_in_user

      # The invoice pages are also served on seller domains, where /login is not routed.
      redirect_to login_url(next: page_path, host: DOMAIN, protocol: PROTOCOL), allow_other_host: true, status: :see_other
    end
end
