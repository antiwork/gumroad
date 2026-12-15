# frozen_string_literal: true

# Sets up the post-purchase cross-sell and the 90/180-day win-back workflows for a seller
# once, at their next completed payout (an existing seller gets them then too). They are published when the seller may send email,
# and a seller who deletes or unpublishes them does not get them back: the marker lives in
# workflow json_data, so a deleted row still counts.
class DefaultAlwaysOnWorkflowsGeneratorService
  CROSS_SELL = "cross_sell"
  WIN_BACK = "win_back"

  TEMPLATES = {
    CROSS_SELL => {
      name: "Post-purchase cross-sell",
      emails: [
        { name: "More from %{seller}", days: 7, message: "<p>Thanks again for your purchase. If you liked it, see what else I have made: <a href=\"%{url}\" target=\"_blank\" rel=\"noopener noreferrer nofollow\">%{url}</a>.</p>" },
      ],
    },
    WIN_BACK => {
      name: "Win-back",
      emails: [
        { name: "It has been a while", days: 90, message: "<p>It has been a while since your last purchase. Here is what is new: <a href=\"%{url}\" target=\"_blank\" rel=\"noopener noreferrer nofollow\">%{url}</a>.</p>" },
        { name: "Still interested?", days: 180, message: "<p>I would love to have you back. Take a look at what I have made since you last bought: <a href=\"%{url}\" target=\"_blank\" rel=\"noopener noreferrer nofollow\">%{url}</a>.</p>" },
      ],
    },
  }.freeze

  def initialize(seller:)
    @seller = seller
  end

  def generate
    # reload first: with_lock/lock! refuse a record carrying unpersisted changes, and the payout
    # batch reads json_data accessors (payout_threshold_cents) off the seller it is about to pay,
    # which fills a NULL json_data column as it reads and leaves the instance unsaved. Without
    # this the generator raised RuntimeError at every payout for those sellers.
    seller.reload
    seller.with_lock { generate_once }
  end

  private
    attr_reader :seller

    def generate_once
      return if seller.suspended?

      if Workflow.always_on_template_set.where(seller_id: seller.id).exists?
        publish_withheld_templates
        return
      end

      publishable = can_publish?
      # requires_new: a failure here rolls back only the workflow rows, so the marker is not left
      # behind and the next completed payout retries instead of skipping the seller forever.
      ActiveRecord::Base.transaction(requires_new: true) do
        TEMPLATES.each do |key, template|
          # Customers only: the templates talk about "your purchase", and audience_type also
          # reaches followers, who never bought anything (Follower#schedule_workflow_jobs).
          workflow = seller.workflows.seller_type.build(name: template[:name])
          workflow.always_on_template = key
          # A win-back only goes to a buyer who has not bought again since the purchase.
          workflow.skip_if_bought_again = (key == WIN_BACK)
          workflow.save!
          template_emails(key).each do |email|
            installment = workflow.installments.create!(
              name: email[:name],
              message: email[:message],
              installment_type: workflow.workflow_type,
              json_data: workflow.json_data,
              seller_id: seller.id,
              send_emails: true,
              # Same as a workflow saved from the composer with "past customers" off (the default).
              # Without this the publish fans out to every customer the seller already has, so a
              # seller who gets these at their payout emails their whole list about a 7-day delay.
              is_for_new_customers_of_workflow: !workflow.send_to_past_customers,
              # These templates only ever mail future buyers, so a seller whose existing audience is
              # over the sending limit (100 customers) while under $100 in total sales must still get
              # them as drafts: the limit's validation raised on create!, rolled the whole generation
              # back and repeated at every completed payout (GUMROAD-2F5).
              skip_sending_limit: true,
            )
            installment.create_installment_rule!(time_period: InstallmentRule::DAY, delayed_delivery_time: email[:days].days.to_i)
          end
          workflow.publish!(skip_content_moderation: true, skip_sending_limit: true) if publishable
        end
      end
    end

    # The templates are created as drafts when the seller cannot send email yet, and the marker is
    # written either way, so a later completed payout has to finish the job: without this the
    # drafts stay unpublished for ever, even once the seller is eligible.
    #
    # A row only counts as withheld when it was never published (first_published_at is nil). That
    # keeps the promise at the top of this file: a seller who unpublished or deleted them does not
    # get them back, and both of those leave first_published_at set.
    #
    # A draft can be edited by the seller before it is published, and an edit to a draft is not
    # moderated (only a publish or an edit of a published email is). So moderation is skipped only
    # while every email still carries our own text; an edited workflow goes through the same check
    # as a publish from the composer. When that check refuses it, it stays a draft for the seller to
    # fix, and the other template still publishes.
    def publish_withheld_templates
      return unless can_publish?

      seller.workflows.alive.always_on_template_set
            .where(published_at: nil, first_published_at: nil)
            .find_each do |workflow|
        next unless TEMPLATES.key?(workflow.always_on_template)

        begin
          # requires_new: a refused email rolls back only this workflow's publish, not the emails
          # of it that were already saved as published, nor the other template.
          ActiveRecord::Base.transaction(requires_new: true) do
            workflow.publish!(skip_content_moderation: unedited_template?(workflow), skip_sending_limit: true)
          end
        rescue ActiveRecord::RecordInvalid => e
          Rails.logger.info("Always-on workflow #{workflow.id} for user #{seller.id} stays a draft: #{e.message}")
        end
      end
    end

    # True when every email of the workflow still has the name and message we generated. The text
    # is rebuilt from the seller's current name and URL, so a seller who changed either since gets
    # the moderation check too, which is the safe side.
    def unedited_template?(workflow)
      generated = template_emails(workflow.always_on_template).map { |email| [email[:name], email[:message]] }
      workflow.installments.alive.pluck(:name, :message).all? { |pair| generated.include?(pair) }
    end

    def template_emails(key)
      TEMPLATES.fetch(key)[:emails].map do |email|
        email.merge(
          name: format(email[:name], seller: seller.display_name),
          message: format(email[:message], url: seller.profile_url),
        )
      end
    end

    # A seller who has not confirmed their email address cannot send email: Installment#publish!
    # raises for them, and that raise rolls the whole generation back at every payout. The
    # eligibility gate alone lets them through, because completed payouts satisfy it, so the
    # confirmation is checked here and the drafts wait, like any other withheld template, until a
    # later payout after the seller confirms (GUMROAD-2E5).
    def can_publish?
      seller.confirmed? && seller.eligible_to_send_emails?
    end
end
