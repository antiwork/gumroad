# frozen_string_literal: true

class CreateCheckoutPageViewIndex < ActiveRecord::Migration[8.1]
  def up
    if Rails.env.production? || Rails.env.staging?
      CheckoutPageView.__elasticsearch__.create_index!(index: "checkout_page_views_v1")
      EsClient.indices.put_alias(name: "checkout_page_views", index: "checkout_page_views_v1")
    else
      CheckoutPageView.__elasticsearch__.create_index!
    end
  end

  def down
    if Rails.env.production? || Rails.env.staging?
      EsClient.indices.delete_alias(name: "checkout_page_views", index: "checkout_page_views_v1")
      CheckoutPageView.__elasticsearch__.delete_index!(index: "checkout_page_views_v1")
    else
      CheckoutPageView.__elasticsearch__.delete_index!
    end
  end
end
