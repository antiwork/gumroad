# frozen_string_literal: true

class EarlyPayoutsController < Sellers::BaseController
  def create
    authorize :early_payout

    result = EarlyPayoutsService.new(current_seller).perform(expected_amount_cents: Integer(params[:amount_cents].to_s, exception: false))

    if result[:success]
      redirect_to balance_path, notice: "Your early payout is on its way."
    else
      redirect_to balance_path, alert: result[:error]
    end
  end
end
