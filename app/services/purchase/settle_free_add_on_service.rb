# frozen_string_literal: true

class Purchase::SettleFreeAddOnService
  def initialize(purchase)
    @purchase = purchase
  end

  def perform
    # The browser and the payment webhook can both finish the same order.
    @purchase.with_lock do
      return unless @purchase.in_progress? && @purchase.dependent_free_add_on?

      states = Purchase.where(id: @purchase.add_on_main_purchase_ids).pluck(:purchase_state)
      if states.intersect?(Purchase::ALL_SUCCESS_STATES_EXCEPT_PREORDER_AUTH) || states.include?("test_successful")
        Purchase::MarkSuccessfulService.new(@purchase).perform
      elsif states.all? { Purchase::CHECKOUT_FAILURE_STATES.include?(_1) || _1 == "preorder_concluded_unsuccessfully" }
        @purchase.error_code = PurchaseErrorCode::NOT_FOR_SALE
        Purchase::MarkFailedService.new(@purchase).perform
      end
    end
  end
end
