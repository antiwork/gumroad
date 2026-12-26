# frozen_string_literal: true

class LibraryTransferMailerPreview < ActionMailer::Preview
  def invite
    LibraryTransferMailer.invite(transfer.token)
  end

  def requested
    LibraryTransferMailer.requested(transfer.token)
  end

  def completed_for_sender
    LibraryTransferMailer.completed_for_sender(User.last&.id, "recipient@example.com", nil, ["A product that stayed"], true)
  end

  def not_completed
    LibraryTransferMailer.not_completed(User.last&.id, "recipient@example.com", ["A product that stayed"])
  end

  def completed_for_recipient
    LibraryTransferMailer.completed_for_recipient(User.last&.id, "sender@example.com", "A product", true)
  end

  private
    def transfer
      LibraryTransfer.create!(sender: User.last, to_email: "recipient@example.com")
    end
end
