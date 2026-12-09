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
  # coin only decides whether this seller gets it. Relaunch only reads, and a seller outside the
  # cohort is excluded rather than assigned: the cohort is decided by the nightly lifecycle pass, and
  # only a seller the pass reached has a frozen arm to be measured in.
  def self.holdout?(seller, program)
    return relaunch_excluded?(seller) if program == Marketing::HoldoutAssignment::RELAUNCH_V1

    Marketing::HoldoutAssignment.for_seller!(seller, program:).marketing_holdout?
  end
  private_class_method :holdout?

  # Relaunch reaches only the sellers the nightly pass froze a coin for. A seller the pass has not
  # reached has no arm, so reaching them would put sellers in the treated population with nothing to
  # compare against and shrink the intent-to-treat denominator the 30/90/180-day readout needs
  # (gp#5125). The flag alone cannot say this: a global :relaunch would otherwise reach everyone.
  def self.relaunch_excluded?(seller)
    return true unless Marketing::HoldoutAssignment.relaunch_cohort?(seller)

    Marketing::HoldoutAssignment.relaunch_holdout?(seller)
  end
  private_class_method :relaunch_excluded?

  def self.flag_enabled?(seller, flag)
    Flipper.enabled?(flag, seller)
  rescue ::Redis::BaseError, RedisClient::Error
    false
  end

  private_class_method :flag_enabled?
end
