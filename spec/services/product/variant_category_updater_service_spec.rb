# frozen_string_literal: true

require "spec_helper"

describe Product::VariantCategoryUpdaterService do
  describe ".perform" do
    context "when trying to update a variant from another product" do
      let(:product) { create(:product) }
      let(:other_product) { create(:product) }
      let(:variant) { create(:variant, name: "Original Variant", variant_category: create(:variant_category, link: product)) }
      let(:other_variant) { create(:variant, name: "Other Variant", variant_category: create(:variant_category, link: other_product)) }
      let(:variant_category_params) do
        {
          id: variant.variant_category.external_id, title: variant.variant_category.title,
          options: [
            {
              id: other_variant.external_id,
              name: other_variant.name,
            }
          ]
        }
      end

      # An id that doesn't resolve under this product used to escape as a bare
      # ActiveRecord::RecordNotFound, which reached the editor as a 500 with no
      # JSON body (gumroad-private#1784). It is now translated into the same
      # Link::LinkInvalid every other save failure uses, carrying a message the
      # seller can act on.
      it "raises a seller-readable error and does not update the variant" do
        expect { Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform }
          .to raise_error(Link::LinkInvalid)
        expect(product.errors.full_messages).to include(a_string_matching(/content shown in the editor may be out of date/))
        expect(variant.reload.name).not_to eq other_variant.name
      end
    end

    describe "notifying subscribers of price changes" do
      let(:product) { create(:product) }
      let(:was_applying_price_changes_to_existing_memberships) { false }
      let(:was_subscription_price_change_effective_date) { 10.days.from_now.to_date }
      let(:variant) do
        create(
          :variant,
          variant_category: create(:variant_category, link: product),
          apply_price_changes_to_existing_memberships: was_applying_price_changes_to_existing_memberships,
          subscription_price_change_effective_date: was_subscription_price_change_effective_date
        )
      end

      let(:variant_category_params) do
        {
          id: variant.variant_category.external_id,
          title: variant.variant_category.title,
          options: [
            {
              id: variant.external_id,
              name: variant.name,
              apply_price_changes_to_existing_memberships:,
              subscription_price_change_effective_date:,
            }
          ]
        }
      end

      context "when apply_price_changes_to_existing_memberships is enabled and the effective date changed" do
        let(:apply_price_changes_to_existing_memberships) { true }
        let(:subscription_price_change_effective_date) { 7.days.from_now.to_date }

        it "schedules ScheduleMembershipPriceUpdatesJob" do
          expect(ScheduleMembershipPriceUpdatesJob).to receive(:perform_async).with(variant.id)

          Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform
        end

        it "schedules it only once the save commits" do
          ActiveRecord::Base.transaction do
            Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform
            expect(ScheduleMembershipPriceUpdatesJob.jobs.size).to eq(0)
          end

          expect(ScheduleMembershipPriceUpdatesJob.jobs.size).to eq(1)
        end
      end

      context "when disabling apply_price_changes_to_existing_memberships" do
        let(:was_applying_price_changes_to_existing_memberships) { true }
        let(:apply_price_changes_to_existing_memberships) { false }
        let(:subscription_price_change_effective_date) { was_subscription_price_change_effective_date }

        it "does not schedule ScheduleMembershipPriceUpdatesJob" do
          expect(ScheduleMembershipPriceUpdatesJob).not_to receive(:perform_async).with(variant.id)
        end

        context "when the flags previously changed" do
          it "does not notify error tracker" do
            expect(ErrorNotifier).not_to receive(:notify)

            Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform
          end
        end

        context "when the effective date previously changed" do
          let(:was_applying_price_changes_to_existing_memberships) { false }
          let(:apply_price_changes_to_existing_memberships) { false }
          let(:was_subscription_price_change_effective_date) { 7.days.from_now.to_date }
          let(:subscription_price_change_effective_date) { 10.days.from_now.to_date }

          it "does not notify error tracker" do
            expect(ErrorNotifier).not_to receive(:notify)

            Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform
          end
        end
      end

      context "when apply_price_changes_to_existing_memberships is enabled but effective date did not change" do
        let(:was_applying_price_changes_to_existing_memberships) { false }
        let(:apply_price_changes_to_existing_memberships) { true }
        let(:subscription_price_change_effective_date) { was_subscription_price_change_effective_date }

        it "notifies error tracker" do
          expect(ErrorNotifier).to receive(:notify).with(/Not notifying subscribers of membership price change/)

          Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform
        end
      end

      context "when changing the effective date and apply_price_changes_to_existing_memberships is already enabled" do
        let(:was_applying_price_changes_to_existing_memberships) { true }
        let(:apply_price_changes_to_existing_memberships) { true }
        let(:subscription_price_change_effective_date) { 7.days.from_now.to_date }

        it "schedules ScheduleMembershipPriceUpdatesJob" do
          expect(ScheduleMembershipPriceUpdatesJob).to receive(:perform_async).with(variant.id)

          Product::VariantCategoryUpdaterService.new(product: product, category_params: variant_category_params).perform
        end
      end
    end

    describe "changing a tier's price without changing the effective date for existing members" do
      let(:product) { create(:membership_product_with_preset_tiered_pricing, recurrence_price_values: [{ monthly: { enabled: true, price_cents: 10_00 } }, { monthly: { enabled: true, price_cents: 20_00 } }]) }
      let(:tier) { product.tiers.first }
      let(:effective_date) { 10.days.from_now.to_date }

      def save_tier(price_cents:, recurrence: "monthly", effective_date: self.effective_date, enabled: true)
        category_params = {
          id: product.tier_category.external_id,
          title: product.tier_category.title,
          options: product.tiers.map do |current|
            next { id: current.external_id, name: current.name, recurrence_price_values: { "monthly" => { enabled: true, price_cents: 20_00 }, recurrence => { enabled: true, price_cents: 20_00 } } } if current != tier

            {
              id: current.external_id,
              name: current.name,
              apply_price_changes_to_existing_memberships: enabled,
              subscription_price_change_effective_date: enabled ? effective_date.iso8601 : nil,
              recurrence_price_values: { "monthly" => { enabled: true, price_cents: 10_00 }, recurrence => { enabled: true, price_cents: } },
            }
          end
        }
        ActiveRecord::Base.transaction do
          described_class.new(product: product.reload, category_params:).perform
        end
      end

      context "when the setting is already on" do
        before { tier.update!(apply_price_changes_to_existing_memberships: true, subscription_price_change_effective_date: effective_date) }

        it "moves existing members to the second price", :sidekiq_inline do
          subscription = create(:membership_purchase, link: product, variant_attributes: [tier], price_cents: 10_00).subscription
          first_raise = create(:subscription_plan_change, subscription:, tier:, recurrence: "monthly", perceived_price_cents: 12_00, for_product_price_change: true, effective_on: 1.month.from_now.to_date)

          save_tier(price_cents: 15_00)

          expect(first_raise.reload).to be_deleted
          expect(subscription.subscription_plan_changes.alive.sole).to have_attributes(for_product_price_change: true, perceived_price_cents: 15_00, notified_subscriber_at: nil)
        end

        it "schedules the update once, after the new price is committed" do
          expect(ScheduleMembershipPriceUpdatesJob).to receive(:perform_async).with(tier.id).once do
            expect(ActiveRecord::Base.connection.open_transactions).to eq(@open_transactions)
          end
          @open_transactions = ActiveRecord::Base.connection.open_transactions

          save_tier(price_cents: 15_00)
        end

        it "schedules the update once when the date changes too" do
          expect(ScheduleMembershipPriceUpdatesJob).to receive(:perform_async).with(tier.id).once

          save_tier(price_cents: 15_00, effective_date: effective_date + 1.day)
        end

        it "schedules nothing when no price changed or a billing period was added" do
          expect(ScheduleMembershipPriceUpdatesJob).not_to receive(:perform_async)

          save_tier(price_cents: 10_00)
          save_tier(price_cents: 100_00, recurrence: "yearly")
        end

        [["closer than 7 days", 5], ["past", -30]].each do |name, days|
          context "when the effective date is #{name}" do
            before { tier.update_columns(subscription_price_change_effective_date: days.days.from_now.to_date) }

            it "refuses the price change and keeps the old price" do
              expect(ScheduleMembershipPriceUpdatesJob).not_to receive(:perform_async)

              expect { save_tier(price_cents: 15_00, effective_date: tier.subscription_price_change_effective_date) }.to raise_error(Link::LinkInvalid)

              expect(product.errors.full_messages).to include("The effective date must be at least 7 days from today")
              expect(tier.reload.prices.alive.sole.price_cents).to eq(10_00)
            end

            it "still saves when no price changed" do
              expect { save_tier(price_cents: 10_00, effective_date: tier.subscription_price_change_effective_date) }.not_to raise_error
            end
          end
        end
      end

      it "schedules nothing when the setting is off" do
        expect(ScheduleMembershipPriceUpdatesJob).not_to receive(:perform_async)

        save_tier(price_cents: 15_00, enabled: false)
      end
    end

    context "when associating files" do
      before do
        @product = create(:product)
        vc = create(:variant_category, link: @product)
        @variant = create(:variant, variant_category: vc)
        @file1 = create(:product_file, link: @product)
        @file2 = create(:product_file, link: @product)
        @variant.product_files << @file1

        @variant_category_params = {
          title: vc.title,
          id: vc.external_id,
          options: [
            {
              id: @variant.external_id,
              name: @variant.name,
              rich_content: [{ id: nil, title: "Page title", description: [@file1, @file2].map { { type: "fileEmbed", attrs: { id: _1.external_id, uid: SecureRandom.uuid } } } }],
            }
          ]
        }
      end

      it "saves new files on versions" do
        Product::VariantCategoryUpdaterService.new(
          product: @product,
          category_params: @variant_category_params
        ).perform

        expect(@variant.reload.product_files).to match_array [@file1, @file2]
      end

      context "when versions are removed" do
        it "marks them as deleted and queues a DeleteProductRichContentWorker" do
          freeze_time do
            expect do
              Product::VariantCategoryUpdaterService.new(
                product: @product,
                category_params: { id: @variant.variant_category.external_id, title: "" },
                # The variant carries files, so the wipe guard requires explicit
                # deletion intent (the seller confirming the removal in the editor).
                confirmed_removed_variant_ids: [@variant.external_id],
                ).perform
            end.to change { @variant.reload.deleted_at }.from(nil).to(Time.current)

            expect(DeleteProductRichContentWorker).to have_enqueued_sidekiq_job(@product.id, @variant.id)
          end
        end

        it "refuses to delete a content-bearing version without explicit confirmation" do
          expect do
            Product::VariantCategoryUpdaterService.new(
              product: @product,
              category_params: { id: @variant.variant_category.external_id, title: "" },
              ).perform
          end.to raise_error(Link::LinkInvalid, /weren't explicitly removed in the editor/)

          expect(@variant.reload.deleted_at).to be_nil
        end
      end
    end

    context "when deleting configured or purchased variants without content" do
      before do
        @product = create(:product)
        @variant_category = create(:variant_category, link: @product)
      end

      def perform_deletion(confirmed_removed_variant_ids: [])
        Product::VariantCategoryUpdaterService.new(
          product: @product,
          category_params: { id: @variant_category.external_id, title: "" },
          confirmed_removed_variant_ids:,
        ).perform
      end

      it "refuses to delete a contentless variant with a custom price when its removal wasn't confirmed" do
        variant = create(:variant, variant_category: @variant_category, price_difference_cents: 500)

        # Simulates a save built from a payload that never loaded this variant
        # (blind omission) — the variant is simply missing, not confirmed removed.
        expect { perform_deletion }.to raise_error(Link::LinkInvalid, /weren't explicitly removed in the editor/)
        expect(variant.reload.deleted_at).to be_nil
      end

      it "refuses to delete a contentless variant with a quantity cap when its removal wasn't confirmed" do
        variant = create(:variant, variant_category: @variant_category, max_purchase_count: 10)

        expect { perform_deletion }.to raise_error(Link::LinkInvalid, /weren't explicitly removed in the editor/)
        expect(variant.reload.deleted_at).to be_nil
      end

      it "refuses to delete a contentless tier closed to new purchases when its removal wasn't confirmed" do
        variant = create(:variant, variant_category: @variant_category, closed_to_new_purchases: true)

        expect { perform_deletion }.to raise_error(Link::LinkInvalid, /weren't explicitly removed in the editor/)
        expect(variant.reload.deleted_at).to be_nil
      end

      it "refuses to delete a purchased contentless variant when its removal wasn't confirmed" do
        variant = create(:variant, variant_category: @variant_category)
        create(:free_purchase, link: @product, variant_attributes: [variant])

        expect { perform_deletion }.to raise_error(Link::LinkInvalid, /weren't explicitly removed in the editor/)
        expect(variant.reload.deleted_at).to be_nil
      end

      it "deletes a configured variant when the seller explicitly confirmed the removal" do
        variant = create(:variant, variant_category: @variant_category, price_difference_cents: 500)

        expect { perform_deletion(confirmed_removed_variant_ids: [variant.external_id]) }
          .to change { variant.reload.deleted_at }.from(nil)
      end

      it "still deletes untouched default variants without any confirmation" do
        variant = create(:variant, variant_category: @variant_category)

        expect { perform_deletion }.to change { variant.reload.deleted_at }.from(nil)
      end

      it "leaves an already-deleted variant's deleted_at where it was" do
        variant = create(:variant, variant_category: @variant_category)
        original_deleted_at = 3.days.ago.change(usec: 0)
        variant.update_columns(deleted_at: original_deleted_at)

        expect { perform_deletion }.not_to change { variant.reload.deleted_at }
        expect(variant.reload.deleted_at).to eq(original_deleted_at)
      end

      it "deletes a live variant in the same batch as an already-deleted one" do
        already_deleted = create(:variant, variant_category: @variant_category)
        original_deleted_at = 3.days.ago.change(usec: 0)
        already_deleted.update_columns(deleted_at: original_deleted_at)
        live = create(:variant, variant_category: @variant_category)

        expect { perform_deletion }.to change { live.reload.deleted_at }.from(nil)
        expect(already_deleted.reload.deleted_at).to eq(original_deleted_at)
      end
    end

    context "when deleting multiple obsolete variants" do
      before do
        @product = create(:product)
        @variant_category = create(:variant_category, link: @product)
        @kept_variant = create(:variant, variant_category: @variant_category)
        @deleted_variants = create_list(:variant, 3, variant_category: @variant_category)
      end

      it "soft-deletes all obsolete variants in batch and enqueues cleanup workers" do
        category_params = {
          id: @variant_category.external_id,
          title: @variant_category.title,
          options: [
            {
              id: @kept_variant.external_id,
              name: @kept_variant.name,
              rich_content: "[]",
            }
          ]
        }

        freeze_time do
          Product::VariantCategoryUpdaterService.new(product: @product, category_params:).perform

          @deleted_variants.each do |variant|
            expect(variant.reload.deleted_at).to eq(Time.current)
            expect(DeleteProductRichContentWorker).to have_enqueued_sidekiq_job(@product.id, variant.id)
            expect(DeleteProductFilesArchivesWorker).to have_enqueued_sidekiq_job(@product.id, variant.id)
          end

          expect(@kept_variant.reload.deleted_at).to be_nil
        end
      end
    end

    context "when variant rich content has a malformed collection shape" do
      before do
        @product = create(:product)
        @variant_category = create(:variant_category, link: @product)
        @variant = create(:variant, variant_category: @variant_category)
      end

      it "treats serialized scalars, serialized objects, and non-string values as an empty collection" do
        ['"text"', '{"page":1}', { page: 1 }, 123].each do |malformed_rich_content|
          expect do
            Product::VariantCategoryUpdaterService.new(
              product: @product,
              category_params: {
                id: @variant_category.external_id,
                title: @variant_category.title,
                options: [{
                  id: @variant.external_id,
                  name: @variant.name,
                  rich_content: malformed_rich_content,
                }]
              }
            ).perform
          end.not_to raise_error
        end

        expect(@variant.reload.alive_rich_contents).to be_empty
      end
    end

    context "when clearing all options from a category" do
      before do
        @product = create(:product)
        @variant_category = create(:variant_category, link: @product)
        @variants = create_list(:variant, 3, variant_category: @variant_category)
      end

      it "soft-deletes all variants in batch and enqueues cleanup workers" do
        category_params = { id: @variant_category.external_id, title: "" }

        freeze_time do
          Product::VariantCategoryUpdaterService.new(product: @product, category_params:).perform

          @variants.each do |variant|
            expect(variant.reload.deleted_at).to eq(Time.current)
            expect(DeleteProductRichContentWorker).to have_enqueued_sidekiq_job(@product.id, variant.id)
            expect(DeleteProductFilesArchivesWorker).to have_enqueued_sidekiq_job(@product.id, variant.id)
          end
        end
      end
    end

    context "for tiered memberships" do
      before :each do
        @product = create(:membership_product)
        @effective_date = 7.days.from_now.to_date
        @variant_category_params = {
          title: "Tier",
          id: @product.tier_category.external_id,
          options: [
            {
              name: "First Tier",
              description: nil,
              price_difference_cents: nil,
              max_purchase_count: 10,
              # Update the product's auto-created default tier in place — it
              # carries a recurring price, so silently dropping it (id: nil for
              # every option) would now be blocked by the deletion-intent guard,
              # just like a stale editor payload would be.
              id: @product.default_tier.external_id,
              url: "http://tier1.com",
              apply_price_changes_to_existing_memberships: true,
              subscription_price_change_effective_date: @effective_date.strftime("%Y-%m-%d"),
            },
            {
              name: "Second Tier",
              description: nil,
              price_difference_cents: nil,
              max_purchase_count: nil,
              id: nil,
            }
          ]
        }
      end

      it "updates the tiers" do
        Product::VariantCategoryUpdaterService.new(
          product: @product,
          category_params: @variant_category_params
        ).perform

        first_tier = @product.reload.tier_category.variants.find_by(name: "First Tier")
        expect(first_tier.max_purchase_count).to eq 10
        expect(first_tier.apply_price_changes_to_existing_memberships).to eq true
        expect(first_tier.subscription_price_change_effective_date).to eq @effective_date
      end

      context "with recurrence pricing" do
        before :each do
          @variant_category_params[:options][0].merge!(
            recurrence_price_values: {
              BasePrice::Recurrence::MONTHLY => {
                enabled: true,
                price_cents: 2005,
              },
              BasePrice::Recurrence::QUARTERLY => {
                enabled: true,
                price_cents: 4500,
              },
              BasePrice::Recurrence::YEARLY => {
                enabled: true,
                price_cents: 12000,
              },
              BasePrice::Recurrence::BIANNUALLY => {
                enabled: false
              },
              BasePrice::Recurrence::EVERY_TWO_YEARS => {
                enabled: false
              }
            }
          )

          @variant_category_params[:options][1].merge!(
            recurrence_price_values: {
              BasePrice::Recurrence::MONTHLY => {
                enabled: true,
                price_cents: 1000,
              },
              BasePrice::Recurrence::QUARTERLY => {
                enabled: true,
                price_cents: 2500,
              },
              BasePrice::Recurrence::YEARLY => {
                enabled: true,
                price_cents: 6000,
              },
              BasePrice::Recurrence::BIANNUALLY => {
                enabled: false
              },
              BasePrice::Recurrence::EVERY_TWO_YEARS => {
                enabled: false
              }
            }
          )
        end

        it "saves variants with valid recurrence prices" do
          Product::VariantCategoryUpdaterService.new(
            product: @product,
            category_params: @variant_category_params
          ).perform

          variants = @product.reload.tier_category.variants
          first_tier_prices = variants.find_by!(name: "First Tier").prices.alive
          second_tier_prices = variants.find_by!(name: "Second Tier").prices.alive

          expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::MONTHLY).price_cents).to eq 2005
          expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::QUARTERLY).price_cents).to eq 4500
          expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::YEARLY).price_cents).to eq 12000
          expect(first_tier_prices.find_by(recurrence: BasePrice::Recurrence::BIANNUALLY)).to be nil
          expect(first_tier_prices.find_by(recurrence: BasePrice::Recurrence::EVERY_TWO_YEARS)).to be nil

          expect(second_tier_prices.find_by!(recurrence: BasePrice::Recurrence::MONTHLY).price_cents).to eq 1000
          expect(second_tier_prices.find_by!(recurrence: BasePrice::Recurrence::QUARTERLY).price_cents).to eq 2500
          expect(second_tier_prices.find_by!(recurrence: BasePrice::Recurrence::YEARLY).price_cents).to eq 6000
          expect(second_tier_prices.find_by(recurrence: BasePrice::Recurrence::BIANNUALLY)).to be nil
          expect(second_tier_prices.find_by(recurrence: BasePrice::Recurrence::EVERY_TWO_YEARS)).to be nil
        end

        context "with pay-what-you-want pricing" do
          before :each do
            @variant_category_params[:options][0][:customizable_price] = "1"
            @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY][:suggested_price_cents] = 2200
            @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::QUARTERLY][:suggested_price_cents] = 4700
            @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::YEARLY][:suggested_price_cents] = 12200
          end

          it "saves suggested prices" do
            Product::VariantCategoryUpdaterService.new(
              product: @product,
              category_params: @variant_category_params
            ).perform

            first_tier = @product.reload.tier_category.variants.find_by(name: "First Tier")
            first_tier_prices = first_tier.prices.alive

            expect(first_tier.customizable_price).to be true
            expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::MONTHLY).suggested_price_cents).to eq 2200
            expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::QUARTERLY).suggested_price_cents).to eq 4700
            expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::YEARLY).suggested_price_cents).to eq 12200
          end

          context "without suggested prices" do
            it "succeeds" do
              @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY][:suggested_price_cents] = nil
              @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::QUARTERLY].delete(:suggested_price_cents)

              Product::VariantCategoryUpdaterService.new(
                product: @product,
                category_params: @variant_category_params
              ).perform

              first_tier = @product.reload.tier_category.variants.find_by(name: "First Tier")
              first_tier_prices = first_tier.prices.alive
              expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::MONTHLY).suggested_price_cents).to be_nil
              expect(first_tier_prices.find_by!(recurrence: BasePrice::Recurrence::QUARTERLY).suggested_price_cents).to be_nil
            end
          end

          context "missing all prices values" do
            it "raises an error" do
              category_params = @variant_category_params
              category_params[:options][0].delete(:recurrence_price_values)

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params:
                ).perform
              end.to raise_error Link::LinkInvalid
              expect(@product.errors.full_messages).to include "Please provide suggested payment options."
            end
          end

          context "with a suggested price that is below price_cents" do
            it "raises an error" do
              @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY][:suggested_price_cents] = 2004

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params: @variant_category_params
                ).perform
              end.to raise_error Link::LinkInvalid
              expect(@product.errors.full_messages).to include "The suggested price you entered was too low."
            end
          end
        end

        context "with invalid recurrences" do
          context "such as missing a price for the default recurrence" do
            it "raises an error" do
              @variant_category_params[:options].each do |option|
                option[:recurrence_price_values].delete(BasePrice::Recurrence::MONTHLY)
              end

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params: @variant_category_params
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "Please provide a price for the default payment option."
            end
          end

          context "such as specifying enabled: false for the default recurrence" do
            it "raises an error" do
              @variant_category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY][:enabled] = false

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params: @variant_category_params
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "Please provide a price for the default payment option."
            end
          end

          context "such as different recurrences for different variants" do
            it "raises an error" do
              category_params = @variant_category_params
              category_params[:options][0][:recurrence_price_values].delete(BasePrice::Recurrence::YEARLY)

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params:
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "All tiers must have the same set of payment options."
            end
          end

          context "such as missing price for a recurrence" do
            it "raises an error" do
              category_params = @variant_category_params
              category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY].delete(:price_cents)

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params:
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "Please provide a price for all selected payment options."
            end
          end

          context "such as a price that is too high" do
            it "raises an error" do
              category_params = @variant_category_params
              category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY][:price_cents] = 100_000_000

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params:
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "Sorry, we don't support pricing products above $999,999.99."
            end
          end

          context "such as a price that is too low" do
            it "raises an error" do
              category_params = @variant_category_params
              category_params[:options][0][:recurrence_price_values][BasePrice::Recurrence::MONTHLY][:price_cents] = 98

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params:
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "Sorry, a product must be at least $0.99."
            end
          end

          context "such as an invalid recurrence option" do
            it "raises an error" do
              category_params = @variant_category_params
              category_params[:options][0][:recurrence_price_values]["whenever"] = {
                enabled: true,
                price_cents: 10000
              }
              category_params[:options][1][:recurrence_price_values]["whenever"] = {
                enabled: true,
                price_cents: 10000
              }

              expect do
                Product::VariantCategoryUpdaterService.new(
                  product: @product,
                  category_params:
                ).perform
              end.to raise_error Link::LinkInvalid

              expect(@product.errors.full_messages).to include "Please provide a valid payment option."
            end
          end
        end
      end

      context "when tiers are removed" do
        it "marks them as deleted and queues a DeleteProductRichContentWorker" do
          tier = @product.tier_category.variants.first

          freeze_time do
            expect do
              Product::VariantCategoryUpdaterService.new(
                product: @product,
                category_params: { id: @product.tier_category.external_id, title: "Monthly" },
                # Tiers carry recurring prices, so the deletion-intent guard
                # requires the seller to have confirmed each removal.
                confirmed_removed_variant_ids: [tier.external_id],
                ).perform
            end.to change { tier.reload.deleted_at }.from(nil).to(Time.current)

            expect(DeleteProductRichContentWorker).to have_enqueued_sidekiq_job(@product.id, tier.id)
          end
        end

        it "refuses to remove a priced tier whose removal wasn't confirmed" do
          tier = @product.tier_category.variants.first

          expect do
            Product::VariantCategoryUpdaterService.new(
              product: @product,
              category_params: { id: @product.tier_category.external_id, title: "Monthly" },
              ).perform
          end.to raise_error(Link::LinkInvalid, /weren't explicitly removed in the editor/)

          expect(tier.reload.deleted_at).to be_nil
        end
      end
    end

    describe "content upsells" do
      before do
        @product = create(:product)
        @variant_category = create(:variant_category, link: @product)
        @variant = create(:variant, variant_category: @variant_category)
        @rich_content = create(:rich_content, entity: @variant, description: [
                                 {
                                   "type" => "paragraph",
                                   "content" => [
                                     {
                                       "type" => "text",
                                       "text" => "Original content"
                                     }
                                   ]
                                 }
                               ])
      end

      it "processes content upsells for variant rich content" do
        new_description = [
          {
            "type" => "paragraph",
            "content" => [
              {
                "type" => "text",
                "text" => "New content"
              }
            ]
          }
        ]

        expect(SaveContentUpsellsService).to receive(:new).with(
          seller: @product.user,
          content: new_description,
          old_content: @rich_content.description
        ).and_call_original

        Product::VariantCategoryUpdaterService.new(
          product: @product,
          category_params: {
            id: @variant_category.external_id,
            title: @variant_category.title,
            options: [
              {
                id: @variant.external_id,
                name: @variant.name,
                rich_content: [
                  {
                    id: @rich_content.external_id,
                    title: "Page title",
                    description: new_description
                  }
                ]
              }
            ]
          }
        ).perform
      end

      it "reports stale file embeds removed from variant content" do
        foreign_product = create(:product, user: @product.user)
        dead_foreign_file = create(:product_file, link: foreign_product, deleted_at: Time.current)
        dead_foreign_embed = { "type" => "fileEmbed", "attrs" => { "id" => dead_foreign_file.external_id, "uid" => SecureRandom.uuid } }
        paragraph = { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Keep me" }] }
        @rich_content.update_column(:description, [dead_foreign_embed])
        id_mappings = { variants: {}, rich_content: {}, removed_file_embeds: {} }

        Product::VariantCategoryUpdaterService.new(
          product: @product,
          category_params: {
            id: @variant_category.external_id,
            title: @variant_category.title,
            options: [
              {
                id: @variant.external_id,
                name: @variant.name,
                rich_content: [
                  {
                    id: @rich_content.external_id,
                    title: "Page title",
                    description: [dead_foreign_embed, paragraph]
                  }
                ]
              }
            ]
          },
          id_mappings:
        ).perform

        expect(id_mappings[:removed_file_embeds]).to eq(
          @rich_content.external_id => [dead_foreign_file.external_id]
        )
        expect(@rich_content.reload.description).to eq([paragraph])
      end
    end

    describe "closing a tier to new purchases" do
      let(:seller) { create(:user) }
      let(:product) { create(:membership_product, user: seller) }
      let(:tier) { product.tiers.first }

      before { Feature.activate_user(:close_membership_tier_to_new_buyers, seller) }

      def save_tier(**option)
        Product::VariantCategoryUpdaterService.new(
          product:,
          category_params: {
            id: tier.variant_category.external_id,
            title: tier.variant_category.title,
            options: [{ id: tier.external_id, name: tier.name, **option }],
          }
        ).perform
        tier.reload
      end

      it "closes and reopens the tier on an explicit value" do
        expect(save_tier(closed_to_new_purchases: true).closed_to_new_purchases?).to be(true)
        expect(save_tier(closed_to_new_purchases: false).closed_to_new_purchases?).to be(false)
      end

      it "casts form-encoded values" do
        expect(save_tier(closed_to_new_purchases: "true").closed_to_new_purchases?).to be(true)
        expect(save_tier(closed_to_new_purchases: "false").closed_to_new_purchases?).to be(false)
      end

      it "keeps a closed tier closed when the save omits the field or sends null" do
        tier.update!(closed_to_new_purchases: true)

        expect(save_tier.closed_to_new_purchases?).to be(true)
        expect(save_tier(closed_to_new_purchases: nil).closed_to_new_purchases?).to be(true)
        expect(save_tier(closed_to_new_purchases: "").closed_to_new_purchases?).to be(true)
      end

      it "leaves the other flags alone" do
        tier.update!(apply_price_changes_to_existing_memberships: true, subscription_price_change_effective_date: 10.days.from_now.to_date)

        save_tier(closed_to_new_purchases: true, apply_price_changes_to_existing_memberships: true, subscription_price_change_effective_date: tier.subscription_price_change_effective_date)

        expect(tier).to have_attributes(closed_to_new_purchases?: true, apply_price_changes_to_existing_memberships?: true)
      end

      it "does not report a skipped price-change notification when only the close setting changes" do
        tier.update!(apply_price_changes_to_existing_memberships: true, subscription_price_change_effective_date: 10.days.from_now.to_date)
        expect(ErrorNotifier).not_to receive(:notify)

        save_tier(closed_to_new_purchases: true, apply_price_changes_to_existing_memberships: true, subscription_price_change_effective_date: tier.subscription_price_change_effective_date)

        expect(tier.closed_to_new_purchases?).to be(true)
      end

      it "closes a tier created in the same save" do
        Product::VariantCategoryUpdaterService.new(
          product:,
          category_params: {
            id: tier.variant_category.external_id,
            title: tier.variant_category.title,
            options: [{ id: tier.external_id, name: tier.name }, { name: "New tier", closed_to_new_purchases: true }],
          }
        ).perform

        expect(product.tier_category.variants.alive.find_by(name: "New tier").closed_to_new_purchases?).to be(true)
      end

      context "when the feature is off for the seller" do
        before { Feature.deactivate_user(:close_membership_tier_to_new_buyers, seller) }

        it "does not persist a close" do
          expect(save_tier(closed_to_new_purchases: true).closed_to_new_purchases?).to be(false)
        end

        it "does not reopen a tier closed while it was on" do
          tier.update!(closed_to_new_purchases: true)

          expect(save_tier(closed_to_new_purchases: false).closed_to_new_purchases?).to be(true)
        end
      end

      it "ignores the field for versions" do
        version_product = create(:product, user: seller)
        version = create(:variant, variant_category: create(:variant_category, link: version_product))

        Product::VariantCategoryUpdaterService.new(
          product: version_product,
          category_params: {
            id: version.variant_category.external_id,
            title: version.variant_category.title,
            options: [{ id: version.external_id, name: version.name, closed_to_new_purchases: true }],
          }
        ).perform

        expect(version.reload.closed_to_new_purchases?).to be(false)
      end
    end
  end
end
