# frozen_string_literal: true

class Settings::ProfilePolicy < ApplicationPolicy
  def show?
    user.role_accountant_for?(seller) ||
    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller) ||
    user.role_support_for?(seller)
  end

  def update?
    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller)
  end

  def update_username?
    user.role_owner_for?(seller)
  end

  def manage_social_connections?
    update_username?
  end

  def permitted_attributes
    # custom_html is intentionally clear-only from this surface: the editor never edits the HTML
    # (the agent + `gumroad user page` CLI author it via the v2 API), it only sends "" to reset.
    # The User#custom_html= setter treats blank as "remove the page".
    user_attributes = [:name, :bio, :custom_html, :product_page_storefront_enabled, :hide_follow_form]
    user_attributes << :hide_wishlist_button if Feature.active?(:wishlist_button_setting, seller)
    user_attributes << :follow_redirect_url if seller.can_set_follow_redirect_url?
    [
      :profile_picture_blob_id,
      :banner_blob_id,
      :profile_version,
      :known_product_id_limit,
      {
        user: user_attributes,
        seller_profile: [:font, :background_color, :highlight_color, :border_radius, :button_hover, :profile_layout],
        tabs: [:name, { sections: [] }],
        # shown_products_version is the editor's copy of a products section's list fingerprint, not a
        # section attribute: the save uses it to detect a list another tab changed.
        sections: [:id, :shown_products_version, *ProfileSectionPolicy::CREATE_ATTRIBUTES, { displayed_posts: [] }]
      }
    ]
  end
end
