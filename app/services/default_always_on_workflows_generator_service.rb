# frozen_string_literal: true

# Sets up the post-purchase cross-sell and the 90/180-day win-back workflows for a seller
# once, at their next completed payout (an existing seller gets them then too). The templates
# stay as drafts until the seller chooses to publish them. A deleted row still counts as
# generated because the marker lives in workflow json_data.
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

  def self.unedited_template?(workflow)
    template = TEMPLATES[workflow.always_on_template]
    return false if template.nil? || workflow.first_published_at.present?

    seller = workflow.seller
    expected = template[:emails].map do |email|
      [format(email[:name], seller: seller.display_name), format(email[:message], url: seller.profile_url)]
    end
    actual = workflow.installments.alive.pluck(:name, :message)
    actual.sort == expected.sort
  end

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

      return if Workflow.always_on_template_set.where(seller_id: seller.id).exists?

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
        end
      end
    end

    def template_emails(key)
      TEMPLATES.fetch(key)[:emails].map do |email|
        email.merge(
          name: format(email[:name], seller: seller.display_name),
          message: format(email[:message], url: seller.profile_url),
        )
      end
    end
end
