# frozen_string_literal: true

module Marketing::Eligibility
  # Which frozen coin decides whether a flag reaches a seller. The auto-marketing tools share one
  # allocation; Relaunch has its own, drawn when the nightly pass put the seller in the cohort.
  PROGRAM_FOR_FLAG = {
    auto_marketing: Marketing::HoldoutAssignment::AUTO_MARKETING,
    flash_sale: Marketing::HoldoutAssignment::AUTO_MARKETING,
    relaunch: Marketing::HoldoutAssignment::RELAUNCH_V1,
  }.freeze

  # RedisFailOpen re-raises a read timeout for a gate it has not memoized; these
  # gates only gate marketing tools, so a stalled read means "not enabled".
  def self.enabled_for?(seller, flag: :auto_marketing)
    return false unless seller.is_a?(User) && seller.persisted?

    program = PROGRAM_FOR_FLAG[flag.to_sym]
    return flag_enabled?(seller, flag) if program.nil?
    return false if holdout?(seller, program)

    flag_enabled?(seller, flag)
  end

  # Auto-marketing assigns the seller on first read, because the tool is open to everyone and the
  # coin only decides whether this seller gets it. Relaunch only reads: the cohort is decided by the
  # nightly lifecycle pass, so a seller with no relaunch row is not held out by this gate - whether
  # Relaunch reaches them at all is the cohort's call, not this one's.
  def self.holdout?(seller, program)
    return Marketing::HoldoutAssignment.relaunch_holdout?(seller) if program == Marketing::HoldoutAssignment::RELAUNCH_V1

    Marketing::HoldoutAssignment.for_seller!(seller, program:).marketing_holdout?
  end
  private_class_method :holdout?

  def self.flag_enabled?(seller, flag)
    Flipper.enabled?(flag, seller)
  rescue ::Redis::BaseError, RedisClient::Error
    false
  end

  private_class_method :flag_enabled?
end
