# frozen_string_literal: true

class AddRefundApprovalRequiredToRefundPolicies < ActiveRecord::Migration[7.1]
  def change
    add_column :refund_policies, :refund_approval_required, :boolean, default: false, null: false
  end
end
