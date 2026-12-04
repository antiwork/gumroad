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
    seller.with_lock { generate_once }
  end

  private
    attr_reader :seller

    def generate_once
      return if seller.suspended?
      return if Workflow.always_on_template_set.where(seller_id: seller.id).exists?

      publishable = seller.eligible_to_send_emails?
      ActiveRecord::Base.transaction do
        TEMPLATES.each do |key, template|
          workflow = seller.workflows.audience_type.build(name: template[:name])
          workflow.always_on_template = key
          # A win-back only goes to a buyer who has not bought again since the purchase.
          workflow.skip_if_bought_again = (key == WIN_BACK)
          workflow.save!
          template[:emails].each do |email|
            installment = workflow.installments.create!(
              name: format(email[:name], seller: seller.display_name),
              message: format(email[:message], url: seller.profile_url),
              installment_type: workflow.workflow_type,
              json_data: workflow.json_data,
              seller_id: seller.id,
              send_emails: true,
            )
            installment.create_installment_rule!(time_period: InstallmentRule::DAY, delayed_delivery_time: email[:days].days.to_i)
          end
          workflow.publish! if publishable
        end
      end
    end
end
