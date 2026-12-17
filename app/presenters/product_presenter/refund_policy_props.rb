# frozen_string_literal: true

# The refund policy a buyer sees for one product: the seller's account-level policy when that is
# turned on, else the product's own policy when it is turned on and exists, else nil.
#
# The native product page (ProductPresenter::ProductProps) and a custom product landing page's
# refund-policy markers (Pages::Interpolator) both read this, so the two never disagree after the
# seller edits Settings > Refund policy or the product's own policy.
class ProductPresenter::RefundPolicyProps
  def self.for(product)
    new(product).props
  end

  def initialize(product)
    @product = product
  end

  # { title:, fine_print:, updated_at: } where fine_print is simple_format HTML or nil.
  def props
    seller = product.user
    if seller.account_level_refund_policy_enabled?
      props_for(seller.refund_policy)
    elsif product.product_refund_policy_enabled? && product.product_refund_policy.present?
      # The enabled flag can be out of sync with the underlying record: a product may have
      # product_refund_policy_enabled set while its ProductRefundPolicy row was deleted or
      # never created. Product::AsJson applies the same presence guard for this reason.
      props_for(product.product_refund_policy)
    end
  end

  private
    attr_reader :product

    def props_for(policy)
      {
        title: policy.title,
        fine_print: policy.fine_print.present? ? ActionController::Base.helpers.simple_format(policy.fine_print) : nil,
        updated_at: policy.updated_at.to_date,
      }
    end
end
