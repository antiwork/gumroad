# frozen_string_literal: true

class ScheduleMembershipPriceUpdatesJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :low

  def perform(tier_id)
    tier = Variant.find(tier_id)
    return unless tier.apply_price_changes_to_existing_memberships?

    product = tier.link
    return unless product.is_tiered_membership?

    product.subscriptions.includes(original_purchase: :variant_attributes).find_each do |subscription|
      next if subscription.charges_completed? || subscription.deactivated?
      next unless subscription.for_tier?(tier)
      effective_on = subscription.end_time_of_subscription
      charges_before = 0
      until effective_on >= tier.subscription_price_change_effective_date
        effective_on += subscription.period
        charges_before += 1
      end

      original_purchase = subscription.original_purchase
      discount_ended = !subscription.discount_applies_to_next_charge?(charges_before:)
      plan_change = subscription.latest_plan_change
      selected_tier = plan_change.present? ? plan_change.tier : subscription.tier
      next if selected_tier.id != tier_id

      selected_recurrence = plan_change.present? ? plan_change.recurrence : subscription.recurrence
      keeps_plan = plan_change.nil? || (plan_change.for_product_price_change? && selected_tier == subscription.tier && selected_recurrence == subscription.recurrence)

      # There is no change to announce or keep when every remaining charge is made at the old price, or when a
      # pay-what-you-want member picked more than the new minimum.
      if (subscription.has_fixed_length? && subscription.remaining_charges_count <= charges_before) || (keeps_plan && picked_above_minimum?(original_purchase))
        subscription.subscription_plan_changes.for_product_price_change.alive.each(&:mark_deleted!)
        next
      end

      existing_price = plan_change.present? ? plan_change.perceived_price_cents : price_cents_on(effective_on, subscription, original_purchase, discount_ended:)
      new_price = nil
      if plan_change.present?
        ActiveRecord::Base.transaction do
          new_product_price = subscription.link.prices.is_buy.alive.find_by(recurrence: plan_change.recurrence) ||
            subscription.link.prices.is_buy.find_by(recurrence: plan_change.recurrence) # use live price if exists, else deleted price

          begin
            subscription.update_current_plan!(
              new_variants: [plan_change.tier],
              new_price: new_product_price,
              new_quantity: plan_change.quantity,
              is_applying_plan_change: true,
              skip_preparing_for_charge: true,
            )
          rescue Subscription::UpdateFailed => e
            Rails.logger.info("ScheduleMembershipPriceUpdatesJob failed for #{subscription.id}: #{e.class} (#{e.message})")
            raise ActiveRecord::Rollback
          end
          new_price = price_cents_on(effective_on, subscription, subscription.reload.original_purchase, discount_ended:)
          raise ActiveRecord::Rollback
        end
      else
        ActiveRecord::Base.transaction do
          original_purchase.set_price_and_rate
          new_price = if discount_ended
            full_price = original_purchase.minimum_paid_price_cents_per_unit_before_discount * original_purchase.quantity
            subscription.price_cents_after_limited_discount(full_price, as_of: effective_on)
          else
            original_purchase.displayed_price_cents
          end
          raise ActiveRecord::Rollback
        end
      end

      # The seller moved the date and kept the price. The replacement has no notice sent yet, so the member
      # is told the new date before paying the new price.
      moved_to_new_date = plan_change&.for_product_price_change? && plan_change.effective_on != effective_on.to_date

      if new_price.nil? || new_price <= 0 || (existing_price == new_price && !moved_to_new_date)
        reason = if new_price.nil?
          "nil price"
        elsif new_price <= 0
          "zero or negative price (#{new_price})"
        else
          "price has not changed"
        end
        ErrorNotifier.notify("Not adding a plan change for membership price change - subscription_id: #{subscription.id} - reason: #{reason}")
        next
      end

      # The seller set the price back to what the member pays now, so nothing is left to change or announce.
      pending_changes = subscription.subscription_plan_changes.alive.not_applied
      if new_price == price_cents_on(effective_on, subscription, original_purchase, discount_ended:) && pending_changes.any? && pending_changes.all?(&:for_product_price_change?)
        pending_changes.each(&:mark_deleted!)
        next
      end

      Rails.logger.info("Adding a plan change for membership price change - subscription_id: #{subscription.id}, tier_id: #{tier_id}, effective_on: #{effective_on}")
      new_plan_change = subscription.subscription_plan_changes.create!(tier: selected_tier,
                                                                       recurrence: selected_recurrence,
                                                                       perceived_price_cents: new_price,
                                                                       for_product_price_change: true,
                                                                       effective_on:)
      subscription.subscription_plan_changes.for_product_price_change.alive.where.not(id: new_plan_change.id).each(&:mark_deleted!)
    end
  end

  private
    # Known only for a member who bought with a code. One who picked the minimum follows it up and down.
    def picked_above_minimum?(purchase)
      discount = purchase.purchase_offer_code_discount
      return false unless purchase.tier&.customizable_price? && discount&.pre_discount_displayed_price_cents.present?

      minimum = [discount.pre_discount_minimum_price_cents, purchase.minimum_paid_price_cents_per_unit_before_discount].max
      discount.pre_discount_displayed_price_cents > minimum * purchase.quantity
    end

    def price_cents_on(date, subscription, purchase, discount_ended:)
      return purchase.displayed_price_cents unless discount_ended

      subscription.price_cents_after_limited_discount(purchase.displayed_price_cents_before_offer_code(include_deleted: true), as_of: date)
    end
end
