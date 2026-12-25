# frozen_string_literal: true

class LibraryTransferMailer < ApplicationMailer
  layout "layouts/email"

  # The recipient may be a stranger, so this mail carries no text the sender or a seller can write.
  def invite(token)
    @transfer = deliverable_transfer(token)
    return unless @transfer

    @sender_email = @transfer.sender.email
    send_mail(to: @transfer.to_email, subject: @transfer.everything? ? "Someone wants to transfer products to you on Gumroad" : "Someone wants to transfer a product to you on Gumroad")
  end

  def requested(token)
    @transfer = deliverable_transfer(token)
    return unless @transfer

    send_mail(to: @transfer.sender.email, subject: "Your transfer is waiting to be accepted")
  end

  def completed_for_sender(sender_id, recipient_email, product_name, skipped_names, includes_membership)
    @recipient_email = recipient_email
    @product_name = product_name
    @skipped_names = skipped_names
    @includes_membership = includes_membership
    send_mail(to: User.find(sender_id).email, subject: skipped_names.any? ? "Some of your products weren't transferred" : "Your transfer is complete")
  end

  def not_completed(sender_id, recipient_email, skipped_names)
    @recipient_email = recipient_email
    @skipped_names = skipped_names
    send_mail(to: User.find(sender_id).email, subject: "We couldn't complete your transfer")
  end

  def completed_for_recipient(recipient_id, sender_email, product_name, includes_membership)
    @sender_email = sender_email
    @product_name = product_name
    @includes_membership = includes_membership
    send_mail(to: User.find(recipient_id).email, subject: @product_name ? "Your product is in your Library" : "Your products are in your Library")
  end

  private
    def deliverable_transfer(token)
      transfer = LibraryTransfer.find(token)
      transfer if transfer&.sender&.account_active?
    end

    def send_mail(to:, subject:)
      @subject = subject
      mail(from: NOREPLY_EMAIL_WITH_NAME, reply_to: NOREPLY_EMAIL, to:, subject:)
    end
end
