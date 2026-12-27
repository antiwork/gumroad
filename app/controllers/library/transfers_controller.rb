# frozen_string_literal: true

class Library::TransfersController < Sellers::BaseController
  layout "inertia"

  before_action :authorize_transfer
  before_action :set_transfer, only: %i[show accept]

  def create
    return render_error("Transfers aren't available on your account yet.") unless LibraryTransfer.enabled_for?(logged_in_user)
    return render_error("Please confirm your email address before you transfer a product.") if logged_in_user.email.blank? || !logged_in_user.confirmed?

    to_email = params[:to_email].to_s.strip.downcase
    return render_error("Please enter a valid email address.") unless EmailFormatValidator.valid?(to_email)
    return render_error("Please enter a different email address from your own.") if to_email.casecmp?(logged_in_user.email)

    purchase = nil
    if params[:purchase_id].present?
      # An ID that doesn't decode is nil, and nil would mean the whole Library.
      purchase_id = Purchase.from_external_id(params[:purchase_id].to_s)
      purchase = Purchase::TransferOwnershipService.transferable_purchases(logged_in_user, purchase_id:).first if purchase_id
      return render_error("This product can't be transferred.") if purchase.nil?

      reason = Purchase::TransferOwnershipService.new(from: logged_in_user).refusal_reason(purchase)
      return render_error(reason) if reason
    elsif params[:everything].to_s != "true" || Purchase::TransferOwnershipService.transferable_purchases(logged_in_user).none?
      return render_error("There is nothing to transfer.")
    end

    unless LibraryTransfer.reserve_daily_send(logged_in_user)
      return render_error("You've sent too many transfers today. Please try again tomorrow.")
    end

    transfer = LibraryTransfer.create!(sender: logged_in_user, to_email:, purchase:)
    LibraryTransferMailer.invite(transfer.token).deliver_later
    LibraryTransferMailer.requested(transfer.token).deliver_later
    render json: { success: true }
  end

  def destroy
    LibraryTransfer.cancel_pending_for(logged_in_user)
    render json: { success: true }
  end

  def show
    set_meta_tag(title: "Accept a transfer")
    render inertia: "Library/Transfer", props: LibraryTransferPresenter.new(transfer: @transfer, recipient: logged_in_user).props
  end

  def accept
    unless LibraryTransferPresenter.new(transfer: @transfer, recipient: logged_in_user).status == "ready"
      return redirect_to library_transfer_path(params[:token]), status: :see_other
    end
    return redirect_to library_path, status: :see_other unless @transfer.claim!

    if @transfer.everything?
      CompleteLibraryTransferJob.perform_async(@transfer.sender_id, logged_in_user.id, @transfer.requested_at.to_i)
      return redirect_to library_path, notice: "Transfer accepted. Your products will show up here in a few minutes.", status: :see_other
    end

    result = @transfer.complete!(logged_in_user)
    return redirect_to library_path, notice: "Transfer accepted.", status: :see_other if result.moved.any?

    # Nothing moved, so the same link has to keep working once the reason is gone.
    @transfer.restore! if result.skipped.any?
    redirect_to library_transfer_path(params[:token]), alert: result.skipped.first&.refusal_reason, status: :see_other
  end

  private
    def authorize_transfer
      authorize Purchase, :transfer?
    end

    def set_transfer
      @transfer = LibraryTransfer.find(params[:token])
    end

    def render_error(message)
      render json: { success: false, error_message: message }, status: :unprocessable_entity
    end
end
