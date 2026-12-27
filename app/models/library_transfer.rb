# frozen_string_literal: true

# A buyer's offer to move one Library product, or all of them, to another email address.
# Nothing moves until the person at that address accepts, so the offer lives in Redis and expires.
class LibraryTransfer
  FEATURE = :library_transfers
  EXPIRES_IN = 7.days
  DAILY_LIMIT = 10

  attr_reader :token, :sender_id, :to_email, :purchase_id, :requested_at

  class << self
    def enabled_for?(sender)
      Feature.active?(FEATURE, sender)
    end

    # A new offer replaces the sender's previous one, so at most one link works at a time.
    def create!(sender:, to_email:, purchase: nil)
      cancel_pending_for(sender)

      transfer = new(
        token: SecureRandom.urlsafe_base64(24),
        sender_id: sender.id,
        to_email:,
        purchase_id: purchase&.id,
        requested_at: Time.current
      )
      transfer.store!
      transfer
    end

    def find(token)
      return unless token.is_a?(String) && token.present?

      json = $redis.get(RedisKey.library_transfer(token))
      return if json.blank?

      attributes = JSON.parse(json).symbolize_keys
      # Two offers sent at the same moment can both be stored; only the one the sender can see and cancel counts.
      return unless $redis.get(RedisKey.library_transfer_pending(attributes[:sender_id])) == token

      new(**attributes, token:, requested_at: Time.zone.at(attributes[:requested_at]))
    end

    def pending_for(sender)
      find($redis.get(RedisKey.library_transfer_pending(sender.id)))
    end

    # Clears the sender's pointer too, so an offer that is being accepted right now can't come back with `restore!`.
    def cancel_pending_for(sender)
      pending_key = RedisKey.library_transfer_pending(sender.id)
      token = $redis.get(pending_key)
      $redis.del(pending_key, RedisKey.library_transfer(token)) if token
    end

    def reserve_daily_send(sender)
      key = RedisKey.library_transfer_daily_count(sender.id, Date.current.iso8601)
      count, _ = $redis.multi do |redis|
        redis.incr(key)
        redis.expire(key, 1.day.to_i)
      end
      count <= DAILY_LIMIT
    end
  end

  def initialize(token:, sender_id:, to_email:, purchase_id:, requested_at:)
    @token = token
    @sender_id = sender_id
    @to_email = to_email
    @purchase_id = purchase_id
    @requested_at = requested_at
  end

  def store!
    $redis.multi do |redis|
      redis.set(RedisKey.library_transfer(token), payload, exat: expires_at.to_i)
      redis.set(RedisKey.library_transfer_pending(sender_id), token, exat: expires_at.to_i)
    end
  end

  # Undoes `claim!`. The sender may have cancelled or sent another offer since; then `find` still ignores this one.
  def restore!
    $redis.set(RedisKey.library_transfer(token), payload, exat: expires_at.to_i)
  end

  # True for only one caller, so a cancel and an accept, or two accepts, can't both win.
  def claim!
    $redis.del(RedisKey.library_transfer(token)).positive?
  end

  def purchases
    Purchase::TransferOwnershipService.transferable_purchases(sender, purchase_id:, purchased_before: requested_at)
  end

  def complete!(recipient)
    result = Purchase::TransferOwnershipService.new(from: sender, to: recipient).perform(purchases)
    if result.moved.any?
      skipped_names = result.skipped.map(&:name).uniq
      # A name from the moved group, not the requested purchase: a bundle moves whole.
      moved_name = result.moved.first.name unless everything?
      renews = result.moved.flat_map(&:subscriptions).any? { _1.reload.alive?(include_pending_cancellation: false) }
      LibraryTransferMailer.completed_for_sender(sender_id, recipient.email, moved_name, skipped_names, renews).deliver_later
      LibraryTransferMailer.completed_for_recipient(recipient.id, sender.email, moved_name, renews).deliver_later
    elsif everything? && result.skipped.any?
      LibraryTransferMailer.not_completed(sender_id, recipient.email, result.skipped.map(&:name).uniq).deliver_later
    end
    result
  end

  def sender
    @_sender ||= User.find_by(id: sender_id)
  end

  def everything?
    purchase_id.nil?
  end

  def product_name
    Purchase.find_by(id: purchase_id)&.link&.name unless everything?
  end

  def expires_at
    requested_at + EXPIRES_IN
  end

  def addressed_to?(user)
    user.email.to_s.casecmp?(to_email)
  end

  private
    def payload
      { sender_id:, to_email:, purchase_id:, requested_at: requested_at.to_i }.to_json
    end
end
