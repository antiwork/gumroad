# frozen_string_literal: true

class Workflow::SaveInstallmentsService
  include InstallmentRuleHelper

  attr_reader :errors, :old_and_new_installment_id_mapping, :saved_installments

  def initialize(seller:, params:, workflow:, preview_email_recipient:, replace_all: true)
    @seller = seller
    @params = params
    @workflow = workflow
    @preview_email_recipient = preview_email_recipient
    @replace_all = replace_all
    @errors = nil
    @old_and_new_installment_id_mapping = {}
    @saved_installments = []
  end

  def process
    unless params[:installments].is_a?(Array)
      workflow.errors.add(:base, "Installments data is required")
      @errors = workflow.errors
      return [false, errors]
    end

    # Moderate before the transaction: it holds the workflow row from its first statement, and
    # holding it across the AI calls stalls every other save of this workflow (GUMROAD-2EH).
    submitted_prechecks = precheck_submitted_emails_moderation
    moderation_prechecks = {}

    begin
      Workflow::SaveLockWait.bound do
        ActiveRecord::Base.transaction do
          workflow.lock!
          unless workflow.alive?
            workflow.errors.add(:base, "The workflow was not found.")
            @errors = workflow.errors
            raise ActiveRecord::Rollback
          end

          if (error = submitted_emails_error)
            workflow.errors.add(:base, error)
            @errors = workflow.errors
            raise ActiveRecord::Rollback
          end

          if workflow.has_never_been_published? && (replace_all || params.key?(:send_to_past_customers))
            @workflow.update!(send_to_past_customers: params[:send_to_past_customers])
          end

          delete_removed_installments if replace_all

          params[:installments].each_with_index do |installment_params, index|
            installment = workflow.installments.alive.find_by_external_id(installment_params[:id])
            if installment.nil? && !replace_all && installment_params[:id].present?
              workflow.errors.add(:base, "The email was not found.")
              @errors = workflow.errors
              raise ActiveRecord::Rollback
            end

            installment ||= workflow.installments.build
            new_installment = installment.new_record?

            installment.name = installment_params[:name] if replace_all || new_installment || installment_params.key?(:name)
            if replace_all || new_installment || installment_params.key?(:message)
              installment.message = SaveContentUpsellsService.new(seller:, content: submitted_message(installment_params), old_content: installment.message_was).from_html
            end
            installment.send_emails = true if replace_all || new_installment
            inherit_workflow_info(installment)
            installment.save!
            moderation_prechecks[installment.id] = submitted_prechecks[index] if submitted_prechecks[index]

            if replace_all || installment_params.key?(:files)
              SaveFilesService.perform(installment, { files: installment_params[:files] || [] }.with_indifferent_access)
            end

            if !replace_all && new_installment && workflow.published_at.present?
              installment.publish!
            end

            if replace_all || installment.installment_rule.nil? || installment_params.key?(:time_duration) || installment_params.key?(:time_period)
              save_installment_rule_and_reschedule_installment(installment, installment_params)
            end

            installment.send_preview_email(preview_email_recipient) if installment_params[:send_preview_email]

            @old_and_new_installment_id_mapping[installment_params[:id]] = installment.external_id
            @saved_installments << installment
          end

          workflow.publish!(moderation_prechecks:) if save_action_name == Workflow::SAVE_AND_PUBLISH_ACTION
          workflow.unpublish! if save_action_name == Workflow::SAVE_AND_UNPUBLISH_ACTION
        end
      end
    rescue Workflow::SaveLockWait::Busy => e
      workflow.errors.add(:base, e.message)
      @errors = workflow.errors
    rescue ActiveRecord::RecordInvalid => e
      @errors = e.record.errors
    rescue Installment::InstallmentInvalid, Installment::PreviewEmailError => e
      workflow.errors.add(:base, e.message)
      @errors = workflow.errors
    end

    if errors
      saved_installments.clear
      old_and_new_installment_id_mapping.clear
    end

    [errors.nil?, errors]
  end

  private
    attr_reader :params, :seller, :workflow, :preview_email_recipient, :replace_all

    def save_action_name
      replace_all ? params[:save_action_name] : Workflow::SAVE_ACTION
    end

    # Why the submitted emails cannot be saved to this workflow at all, if they cannot.
    def submitted_emails_error
      return "An abandoned cart workflow can only have one email." if workflow.abandoned_cart_type? && invalid_abandoned_cart_email_count?

      Workflow::OPENED_NO_CLICK_HOUR_DELAY_ERROR if workflow.opened_no_click_trigger? && params[:installments].any? { _1[:time_period] == InstallmentRule::HOUR }
    end

    def submitted_message(installment_params)
      message = installment_params[:message]
      if workflow.abandoned_cart_type? && message.exclude?(Installment::PRODUCT_LIST_PLACEHOLDER_TAG_NAME)
        message += "<#{Installment::PRODUCT_LIST_PLACEHOLDER_TAG_NAME} />"
      end
      message
    end

    # Moderates the submitted emails of a save that will publish the workflow, with no lock taken.
    # The result is one Installment#precheck_content_moderation per submitted email, in order.
    #
    # The emails are not saved yet, so each one is checked as a copy holding the name and the message
    # the save is going to store. Installment#publish! compares that with the saved row, so an email
    # whose stored content turns out different (a new upsell card gets its id while saving, another
    # request changed the workflow) is moderated again under the lock.
    def precheck_submitted_emails_moderation
      return [] unless save_action_name == Workflow::SAVE_AND_PUBLISH_ACTION
      return [] unless workflow.alive? && workflow.publish_needs_moderation?
      return [] if submitted_emails_error

      params[:installments].map do |installment_params|
        candidate = workflow.installments.alive.find_by_external_id(installment_params[:id])
        # Built from ids, not through the association: a record built there would be saved with the workflow.
        candidate ||= Installment.new(workflow_id: workflow.id, link_id: workflow.link_id)
        candidate.seller_id = workflow.seller_id
        candidate.name = installment_params[:name]
        # What SaveContentUpsellsService#from_html stores for a message with no new upsell card.
        candidate.message = Nokogiri::HTML.fragment(submitted_message(installment_params)).to_html
        candidate.precheck_content_moderation
      end
    end

    def invalid_abandoned_cart_email_count?
      return params[:installments].size != 1 if replace_all

      final_count = workflow.installments.alive.count + params[:installments].count { _1[:id].blank? }
      final_count != 1
    end

    def delete_removed_installments
      deleted_external_ids = workflow.installments.alive.map(&:external_id) - params[:installments].pluck(:id)
      workflow.installments.by_external_ids(deleted_external_ids).find_each do |installment|
        installment.installment_rule&.advance_version!
        installment.mark_deleted!
        installment.installment_rule&.mark_deleted!
      end
    end

    def inherit_workflow_info(installment)
      if installment.new_record? || workflow.has_never_been_published?
        installment.installment_type = workflow.workflow_type
        installment.json_data = workflow.json_data
        installment.seller_id = workflow.seller_id
        installment.link_id = workflow.link_id
        installment.base_variant_id = workflow.base_variant_id
        installment.is_for_new_customers_of_workflow = !workflow.send_to_past_customers
      end

      installment.published_at = workflow.published_at if replace_all
      if replace_all || installment.new_record?
        installment.workflow_installment_published_once_already = workflow.first_published_at.present?
      end
    end

    def save_installment_rule_and_reschedule_installment(installment, installment_params)
      rule = installment.installment_rule || installment.build_installment_rule
      # Hold the row lock before Redis marks the new version. Cache expiry then falls back to a blocked primary read.
      rule.lock! if rule.persisted?
      if replace_all
        new_time_period = installment_params[:time_period]
        new_delayed_delivery_time = convert_to_seconds(installment_params[:time_duration], new_time_period)
      else
        new_time_period = installment_params.key?(:time_period) ? installment_params[:time_period] : rule.time_period
        new_time_duration = installment_params.key?(:time_duration) ? installment_params[:time_duration] : rule.displayable_time_duration
        new_delayed_delivery_time = convert_to_seconds(new_time_duration, new_time_period)
      end
      old_delayed_delivery_time = rule.delayed_delivery_time
      rule.time_period = new_time_period

      # only reschedule new jobs if delivery time changes
      if old_delayed_delivery_time == new_delayed_delivery_time
        rule.save!
        return
      end

      rule.delayed_delivery_time = new_delayed_delivery_time
      rule.save!

      if installment.published_at.present? && save_action_name == Workflow::SAVE_ACTION
        WorkflowInstallmentScheduleIntent.enqueue!(
          installment:,
          rule_version: rule.version,
          old_delayed_delivery_time:,
          cutoff_reference_time: Time.current
        )
      end
    end
end
