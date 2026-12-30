# frozen_string_literal: true

class ProductAffiliate < ApplicationRecord
  class WorkflowJobNotEnqueuedError < StandardError; end

  WORKFLOW_SCHEDULE_DISPATCH_LEASE = 15.minutes

  # The unique index that enforces one assignment per affiliate and product.
  UNIQUE_ASSIGNMENT_INDEX = "index_affiliates_links_on_affiliate_id_and_link_id"

  include FlagShihTzu

  self.table_name = "affiliates_links"

  belongs_to :affiliate
  belongs_to :product, class_name: "Link", foreign_key: :link_id

  around_save :serialize_assignment
  before_validation :lock_assignment_rows, prepend: true
  before_destroy :lock_assignment_rows
  validate :affiliate_is_unique_for_product
  validates :affiliate_basis_points, presence: true, if: -> { affiliate.is_a?(Collaborator) && !affiliate.apply_to_all_products? }
  validates :affiliate_basis_points, numericality: { greater_than_or_equal_to: Collaborator::MIN_PERCENT_COMMISSION * 100,
                                                     less_than_or_equal_to: Collaborator::MAX_PERCENT_COMMISSION * 100,
                                                     allow_nil: true }, if: -> { affiliate.is_a?(Collaborator) }
  validate :product_is_eligible_for_collabs, if: -> { affiliate.is_a?(Collaborator) }
  after_create :enable_product_collaborator_flag, if: -> { affiliate.is_a?(Collaborator) }
  after_destroy :disable_product_collaborator_flag, if: -> { affiliate.is_a?(Collaborator) }
  after_create :update_audience_member_with_added_product
  after_destroy :update_audience_member_with_removed_product
  before_create :assign_workflow_schedule_token, if: -> { affiliate.is_a?(DirectAffiliate) }
  after_create :enqueue_workflow_jobs, if: -> { affiliate.is_a?(DirectAffiliate) }

  has_flags 1 => :dont_show_as_co_creator

  def self.create_if_missing!(affiliate:, product:)
    assignments = where(affiliate:, product:)
    assignment_id = assignments.pick(:id)
    if assignment_id
      current_assignment = where(id: assignment_id, affiliate_id: affiliate.id, link_id: product.id)
      return false if current_assignment.lock("LOCK IN SHARE MODE").exists?
    end

    transaction do
      product.lock!
      affiliate.with_lock do
        # Re-read by primary key as a locking read: a locking read of a missing
        # (affiliate_id, link_id) pair takes a gap lock on the unique index that deadlocks
        # two inserts at its tail (Sentry GUMROAD-2KB). A primary key read locks only the
        # row it finds. The product and affiliate rows are already locked here, and a row
        # committed after this transaction's snapshot is caught by the unique index below.
        if (locked_assignment_id = assignments.pick(:id))
          current_assignment = where(id: locked_assignment_id, affiliate_id: affiliate.id, link_id: product.id)
          return false if current_assignment.lock("LOCK IN SHARE MODE").exists?
        end

        assignment = new(affiliate:, product:)
        assignment.send(:save_with_assignment_lock!)
        true
      end
    end
  rescue ActiveRecord::RecordNotUnique => e
    raise unless e.message.include?(UNIQUE_ASSIGNMENT_INDEX)
    false
  end

  def affiliate_percentage
    return unless affiliate_basis_points.present?
    affiliate_basis_points / 100
  end

  def enqueue_workflow_jobs
    return unless self.class.where(workflow_schedule_token:).minimum(:id) == id

    token = workflow_schedule_token
    AfterCommitEverywhere.after_commit do
      self.class.enqueue_workflow_schedule(token)
    end
  end

  def self.enqueue_workflow_schedule(workflow_schedule_token)
    claimed_token = claim_workflow_schedule(workflow_schedule_token)
    return if claimed_token.nil?

    job_id = ScheduleAffiliateWorkflowJobsJob.perform_async(claimed_token)
    raise WorkflowJobNotEnqueuedError, "Sidekiq did not enqueue the affiliate workflow" if job_id.blank?

    job_id
  rescue => e
    Rails.logger.error("[#{name}] could not enqueue workflow_schedule_token=#{workflow_schedule_token}: #{e.class}: #{e.message}")
    begin
      where(workflow_schedule_token: claimed_token).update_all(workflow_schedule_token:) if claimed_token
    rescue => release_error
      Rails.logger.error("[#{name}] could not release workflow_schedule_token=#{claimed_token}: #{release_error.class}: #{release_error.message}")
    end
    nil
  end

  def self.workflow_schedule_dispatchable?(workflow_schedule_token)
    claimed_at = Integer(workflow_schedule_token.to_s.split(":", 2).first, exception: false)
    claimed_at.nil? || Time.zone.at(claimed_at) <= WORKFLOW_SCHEDULE_DISPATCH_LEASE.ago
  end

  def self.workflow_schedule_token
    transaction = connection.current_transaction
    raise WorkflowJobNotEnqueuedError, "A database transaction is required" unless transaction.open?

    # Rails 7.1 has no public transaction ID. One root token keeps bulk assignment scheduling bounded.
    transaction = transaction.instance_variable_get(:@parent) while transaction.instance_variable_get(:@parent)
    transaction.instance_variable_get(:@affiliate_workflow_schedule_token) ||
      transaction.instance_variable_set(:@affiliate_workflow_schedule_token, SecureRandom.uuid)
  end

  private
    def self.claim_workflow_schedule(workflow_schedule_token)
      transaction do
        assignments = where(workflow_schedule_token:).lock.to_a
        next if assignments.empty?

        claimed_token = "#{Time.current.to_i}:#{SecureRandom.uuid}"
        where(id: assignments.map(&:id), workflow_schedule_token:).update_all(workflow_schedule_token: claimed_token)
        claimed_token
      end
    end
    private_class_method :claim_workflow_schedule

    def assign_workflow_schedule_token
      self.workflow_schedule_token = self.class.workflow_schedule_token
    end

    def save_with_assignment_lock!
      @assignment_lock_held = true
      save!
    ensure
      @assignment_lock_held = false
    end

    def serialize_assignment
      return yield if @assignment_lock_held
      return yield if affiliate_id.nil? || link_id.nil?

      lock_assignment_rows
      affiliate_is_unique_for_product
      raise_affiliate_taken if errors.of_kind?(:affiliate, :taken)

      begin
        yield
      rescue ActiveRecord::RecordNotUnique => e
        # The check above is a plain read, so under REPEATABLE READ it can miss a row a
        # concurrent writer committed after this transaction's snapshot. The unique index
        # still refuses the duplicate; report it as the ordinary validation error.
        raise unless e.message.include?(UNIQUE_ASSIGNMENT_INDEX)

        errors.add(:affiliate, :taken)
        raise_affiliate_taken
      end
    end

    def raise_affiliate_taken
      affiliate.errors.add(:base, errors.full_messages_for(:affiliate).first)
      raise ActiveRecord::RecordInvalid, self
    end

    def lock_assignment_rows
      return if @assignment_lock_held
      return if affiliate_id.nil? || link_id.nil?

      # Assignment callbacks can update the product, so every write locks the product first.
      product.lock!
      Affiliate.where(id: affiliate_id).lock.load
    end

    # A plain read, never `.lock`: the product and affiliate rows are already locked
    # (lock_assignment_rows), which serializes every write of this assignment, and a
    # locking read of a missing pair takes a gap lock on the unique index. Two writers
    # inserting near the end of that index each held that gap lock and then deadlocked
    # on the INSERT (Sentry GUMROAD-2KB). The unique index still enforces the rule
    # (see serialize_assignment and .create_if_missing!).
    def affiliate_is_unique_for_product
      return if affiliate_id.nil? || link_id.nil?
      return if @assignment_lock_held

      matching_assignments = ProductAffiliate.where(affiliate_id:, link_id:)
      matching_assignments = matching_assignments.where.not(id:) if persisted?
      errors.add(:affiliate, :taken) if matching_assignments.exists?
    end

    def enable_product_collaborator_flag
      product.update!(is_collab: true)
    end

    def disable_product_collaborator_flag
      product.update!(is_collab: false)
    end

    def update_audience_member_with_added_product
      affiliate.update_audience_member_with_added_product(link_id)
    end

    def update_audience_member_with_removed_product
      affiliate.update_audience_member_with_removed_product(link_id)
    end

    def product_is_eligible_for_collabs
      return unless product.has_another_collaborator?(collaborator: affiliate)
      errors.add :base, "This product is not eligible for the Gumroad Affiliate Program."
    end
end
