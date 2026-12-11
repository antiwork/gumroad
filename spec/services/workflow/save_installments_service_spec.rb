# frozen_string_literal: true

require "spec_helper"

describe Workflow::SaveInstallmentsService do
  before do
    allow_any_instance_of(User).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
    stripe_connect_account = create(:merchant_account_stripe_connect, user: seller)
    create(:purchase, seller:, link: product, merchant_account: stripe_connect_account)
  end

  describe "#process" do
    let(:seller) { create(:user) }
    let(:preview_email_recipient) { seller }
    let(:product) { create(:product, user: seller) }
    let!(:workflow) { create(:workflow, seller:, link: product, workflow_type: Workflow::PRODUCT_TYPE) }
    let(:params) { { save_action_name: Workflow::SAVE_ACTION, send_to_past_customers: false, installments: [] } }
    let(:default_installment_params) do
      {
        name: "An email",
        message: "Lorem ipsum",
        time_duration: 1,
        time_period: "hour",
        send_preview_email: false,
        files: [],
      }
    end

    def process_and_perform_assertions_for_created_installments
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, files: [{ external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/file1.mp4", position: 1, stream_only: true, subtitle_files: [{ url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub1-uuid/en.srt", language: "English" }, { url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub2-uuid/es.srt", language: "Spanish" }] }, { external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/file.pdf", position: 2, stream_only: false, subtitle_files: [] }])]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect { service.process }.to change { workflow.installments.alive.count }.by(1)
      installment = workflow.installments.alive.last
      expect(installment.name).to eq("An email")
      expect(installment.message).to eq("Lorem ipsum")
      expect(installment.send_emails).to be(true)
      expect(installment.installment_type).to eq(workflow.workflow_type)
      expect(installment.json_data).to eq(workflow.json_data)
      expect(installment.seller_id).to eq(workflow.seller_id)
      expect(installment.link_id).to eq(workflow.link_id)
      expect(installment.base_variant_id).to eq(workflow.base_variant_id)
      expect(installment.is_for_new_customers_of_workflow).to eq(!workflow.send_to_past_customers)
      expect(installment.published_at).to eq(workflow.published_at)
      expect(installment.workflow_installment_published_once_already).to eq(workflow.first_published_at.present?)
      expect(installment.installment_rule.delayed_delivery_time).to eq(1.hour.to_i)
      expect(installment.installment_rule.time_period).to eq("hour")
      expect(installment.alive_product_files.count).to eq(2)
      file1 = installment.alive_product_files.first
      expect(file1.url).to eq("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/file1.mp4")
      expect(file1.position).to eq(1)
      expect(file1.stream_only).to be(true)
      expect(file1.filegroup).to eq("video")
      expect(file1.subtitle_files.alive.pluck(:language, :url)).to eq([["English", "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub1-uuid/en.srt"], ["Spanish", "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub2-uuid/es.srt"]])
      file2 = installment.alive_product_files.last
      expect(file2.url).to eq("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/file.pdf")
      expect(file2.position).to eq(2)
      expect(file2.stream_only).to be(false)
      expect(file2.filegroup).to eq("document")
    end

    def process_and_perform_assertions_for_updated_installments
      installment = create(:workflow_installment, seller:, link: product, workflow:, name: "Installment 1", message: "Message 1")
      video = create(:product_file, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/video.mp", link: nil, position: 1, stream_only: true)
      video.subtitle_files << create(:subtitle_file, product_file: video, language: "English", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub1-uuid/en.srt")
      video.subtitle_files << create(:subtitle_file, product_file: video, language: "Spanish", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub2-uuid/es.srt")
      pdf = create(:product_file, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/doc.pdf", link: nil, position: 2, stream_only: false)
      audio = create(:product_file, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/audio.mp3", link: nil, position: 3, stream_only: false)
      params[:installments] = [default_installment_params.merge(id: installment.external_id, name: "Installment 1 (edited)", message: "Updated message", time_duration: 2, time_period: "day", files: [{ external_id: video.external_id, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/video.mp4", position: 1, stream_only: true, subtitle_files: [{ url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub1-uuid/en.srt", language: "English" }, { url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub2-uuid/es.srt", language: "German" }] }, { external_id: pdf.external_id, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/doc.pdf", position: 2, stream_only: false, subtitle_files: [] }, { external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/book.epub", position: 3, stream_only: false, subtitle_files: [] }])]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect { service.process }.to change { workflow.installments.alive.count }.by(0)
      expect(installment.reload.name).to eq("Installment 1 (edited)")
      expect(installment.message).to eq("Updated message")
      expect(installment.send_emails).to be(true)
      expect(installment.installment_type).to eq(workflow.workflow_type)
      expect(installment.json_data).to eq(workflow.json_data)
      expect(installment.seller_id).to eq(workflow.seller_id)
      expect(installment.link_id).to eq(workflow.link_id)
      expect(installment.base_variant_id).to eq(workflow.base_variant_id)
      expect(installment.is_for_new_customers_of_workflow).to eq(!workflow.send_to_past_customers)
      expect(installment.published_at).to eq(workflow.published_at)
      expect(installment.workflow_installment_published_once_already).to eq(workflow.first_published_at.present?)
      expect(installment.installment_rule.delayed_delivery_time).to eq(2.days.to_i)
      expect(installment.installment_rule.time_period).to eq("day")
      expect(installment.alive_product_files.count).to eq(3)
      file1 = installment.alive_product_files.first
      expect(file1.url).to eq("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/video.mp4")
      expect(file1.position).to eq(1)
      expect(file1.stream_only).to be(true)
      expect(file1.filegroup).to eq("video")
      expect(file1.subtitle_files.alive.pluck(:language, :url)).to eq([["English", "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub1-uuid/en.srt"], ["German", "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/sub2-uuid/es.srt"]])
      file2 = installment.alive_product_files.second
      expect(file2.url).to eq("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/doc.pdf")
      expect(file2.position).to eq(2)
      expect(file2.stream_only).to be(false)
      expect(file2.filegroup).to eq("document")
      file3 = installment.alive_product_files.last
      expect(file3.url).to eq("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/book.epub")
      expect(file3.position).to eq(3)
      expect(file3.stream_only).to be(false)
      expect(file3.filegroup).to eq("document")
      expect(audio.reload.alive?).to be(false)
    end

    it "locks the workflow before checking that it is alive" do
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect(workflow).to receive(:lock!).ordered.and_call_original
      expect(workflow).to receive(:alive?).ordered.and_call_original

      expect(service.process).to eq([true, nil])
    end

    it "does not add an installment after the workflow is deleted" do
      Workflow.where(id: workflow.id).update_all(deleted_at: Time.current)
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid)]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

      expect do
        success, errors = service.process

        expect(success).to be(false)
        expect(errors.full_messages.first).to eq("The workflow was not found.")
      end.not_to change { workflow.installments.count }
    end

    describe "for an abandoned cart workflow" do
      let!(:workflow) { create(:workflow, seller:, link: product, workflow_type: Workflow::ABANDONED_CART_TYPE) }

      it "returns an error when the number of saved installments are zero" do
        params[:installments] = []

        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
        expect do
          success, error = service.process

          expect(success).to be(false)
          expect(error.full_messages.first).to eq("An abandoned cart workflow can only have one email.")
        end.to_not change { workflow.installments.alive.count }
      end

      it "returns an error while saving more than one installment" do
        params[:installments] = [default_installment_params, default_installment_params]

        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
        expect do
          success, error = service.process

          expect(success).to be(false)
          expect(error.full_messages.first).to eq("An abandoned cart workflow can only have one email.")
        end.to_not change { workflow.installments.alive.count }
      end

      it "saves only one installment" do
        params[:installments] = [default_installment_params.merge(message: "Lorem ipsum<product-list-placeholder></product-list-placeholder>")]

        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
        expect do
          success, error = service.process

          expect(success).to be(true)
          expect(error).to be_nil
        end.to change { workflow.installments.alive.count }.by(1)

        installment = workflow.installments.alive.last
        expect(installment.message).to eq("Lorem ipsum<product-list-placeholder></product-list-placeholder>")
      end

      it "updates the existing installment during a partial save" do
        installment = create(:workflow_installment, seller:, link: product, workflow:, name: "Original name", message: "Original message")
        installment.installment_rule.update!(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        params[:installments] = [{ id: installment.external_id, message: "Updated message" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect do
          success, errors = service.process

          expect(success).to be(true)
          expect(errors).to be_nil
        end.not_to change { workflow.installments.alive.count }

        expect(installment.reload).to have_attributes(
          name: "Original name",
          message: "Updated message<product-list-placeholder></product-list-placeholder>"
        )
      end

      it "rejects a second installment during a partial save" do
        installment = create(:workflow_installment, seller:, link: product, workflow:)
        installment.installment_rule.update!(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        params[:installments] = [default_installment_params.merge(id: nil)]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect do
          success, errors = service.process

          expect(success).to be(false)
          expect(errors.full_messages.first).to eq("An abandoned cart workflow can only have one email.")
        end.not_to change { workflow.installments.alive.count }
      end

      it "rejects two blank-ID creates during a partial save" do
        params[:installments] = [
          default_installment_params.merge(id: nil),
          default_installment_params.merge(id: ""),
        ]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect do
          success, errors = service.process

          expect(success).to be(false)
          expect(errors.full_messages.first).to eq("An abandoned cart workflow can only have one email.")
        end.not_to change { workflow.installments.alive.count }
      end

      it "appends the <product-list-placeholder /> tag to the message if it's missing" do
        params[:installments] = [default_installment_params.merge(message: "Lorem ipsum")]

        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
        expect do
          service.process
        end.to change { workflow.installments.alive.count }.by(1)

        installment = workflow.installments.alive.last
        expect(installment.message).to eq("Lorem ipsum<product-list-placeholder></product-list-placeholder>")
      end
    end

    it "creates installments" do
      expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

      process_and_perform_assertions_for_created_installments
    end

    it "creates installments and publishes them if save_action_name is 'save_and_publish'" do
      params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION

      expect(ScheduleWorkflowInstallmentJob).to receive(:perform_async).and_call_original

      expect do
        process_and_perform_assertions_for_created_installments
      end.to change { workflow.reload.published_at }.from(nil).to(kind_of(Time))
         .and change { workflow.first_published_at }.from(nil).to(kind_of(Time))
         .and change { workflow.installments.alive.pluck(:published_at).uniq }.from([]).to([kind_of(Time)])
    end

    it "updates installments" do
      expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

      process_and_perform_assertions_for_updated_installments
    end

    it "updates installments and publishes them if save_action_name is 'save_and_publish'" do
      params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION

      expect(ScheduleWorkflowInstallmentJob).to receive(:perform_async).and_call_original

      expect do
        process_and_perform_assertions_for_updated_installments
      end.to change { workflow.reload.published_at }.from(nil).to(kind_of(Time))
         .and change { workflow.first_published_at }.from(nil).to(kind_of(Time))

      expect(workflow.installments.alive.pluck(:published_at).uniq).to eq([workflow.published_at])
    end

    it "updates installments and unpublishes them if save_action_name is 'save_and_unpublish'" do
      workflow.publish!

      params[:save_action_name] = Workflow::SAVE_AND_UNPUBLISH_ACTION

      expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

      expect do
        expect do
          process_and_perform_assertions_for_updated_installments
        end.to change { workflow.reload.published_at }.from(kind_of(Time)).to(nil)
      end.not_to change { workflow.first_published_at }

      expect(workflow.installments.alive.pluck(:published_at).uniq).to eq([nil])
    end

    describe "for an opened, no click workflow" do
      let(:watched_post) { create(:published_installment, seller:, link: product) }
      let!(:workflow) do
        create(:workflow, seller:, link: product, workflow_trigger: Workflow::OPENED_NO_CLICK_WORKFLOW_TRIGGER, workflow_trigger_post_id: watched_post.external_id)
      end

      it "rejects an hour delay because the scan runs once a day" do
        params[:installments] = [default_installment_params]

        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
        expect do
          success, errors = service.process

          expect(success).to be(false)
          expect(errors.full_messages.first).to eq("An opened, no click email waits in days, weeks, or months. Its emails go out once a day.")
        end.to_not change { workflow.installments.alive.count }
      end

      it "saves a day delay" do
        params[:installments] = [default_installment_params.merge(time_period: "day")]

        success, _ = described_class.new(seller:, params:, workflow:, preview_email_recipient:).process

        expect(success).to be(true)
        expect(workflow.installments.alive.sole.installment_rule.time_period).to eq("day")
      end
    end

    context "when content moderation flags one email during publish" do
      before do
        allow(ContentModeration::ModerateRecordService).to receive(:check) do |record, _entity_type|
          if record.name == "Flagged email"
            ContentModeration::ModerateRecordService::CheckResult.new(
              passed: false,
              reasons: ["spam: aggressive call-to-action phrases ('Watch HERE') without providing substantial information"]
            )
          else
            ContentModeration::ModerateRecordService::CheckResult.new(passed: true, reasons: [])
          end
        end
      end

      it "returns an error naming the flagged email and the category, and does not publish" do
        params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION
        params[:installments] = [
          default_installment_params.merge(id: SecureRandom.uuid, name: "Clean email"),
          default_installment_params.merge(id: SecureRandom.uuid, name: "Flagged email"),
        ]

        success, errors = described_class.new(seller:, params:, workflow:, preview_email_recipient:).process

        expect(success).to be(false)
        message = errors.full_messages.first
        expect(message).to include('The email "Flagged email"')
        expect(message).to include("content that reads as promotional spam")
        expect(workflow.reload.published_at).to be_nil
      end

      it "moderates each submitted email once, before the save, when publishing" do
        params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION
        params[:installments] = [
          default_installment_params.merge(id: SecureRandom.uuid, name: "Clean email"),
          default_installment_params.merge(id: SecureRandom.uuid, name: "Another clean email"),
        ]

        success, _ = described_class.new(seller:, params:, workflow:, preview_email_recipient:).process

        expect(success).to be(true)
        expect(workflow.reload.published_at).to be_present
        expect(ContentModeration::ModerateRecordService).to have_received(:check).twice
      end

      it "moderates the saved email again, and refuses a flagged result, when it differs from what was checked before the save" do
        upsell_product = create(:product, user: seller, price_cents: 1000)
        # A new upsell card gets its id while saving, so the stored message is not the one checked up front.
        message = %(<p>Lorem ipsum</p><upsell-card productid="#{upsell_product.external_id}"></upsell-card>)
        checked_messages = []
        allow(ContentModeration::ModerateRecordService).to receive(:check) do |record, _entity_type|
          checked_messages << record.message
          ContentModeration::ModerateRecordService::CheckResult.new(passed: checked_messages.size == 1, reasons: ["spam"])
        end
        params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION
        params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, name: "Upsell email", message:)]

        success, errors = described_class.new(seller:, params:, workflow:, preview_email_recipient:).process

        expect(success).to be(false)
        expect(errors.full_messages.first).to include('The email "Upsell email"')
        expect(checked_messages.size).to eq(2)
        expect(checked_messages.first).not_to include(" id=")
        expect(checked_messages.last).to include(" id=")
        expect(workflow.reload.published_at).to be_nil
        expect(workflow.installments.alive).to be_empty
        expect(seller.upsells.count).to eq(0)
      end

      it "rolls back a flagged partial create on a published workflow" do
        published_at = 2.days.ago.change(usec: 0)
        workflow.update!(published_at:, first_published_at: published_at)
        upsell_product = create(:product, user: seller, price_cents: 1000)
        message = %(<upsell-card productid="#{upsell_product.external_id}" discount='{"type":"fixed","cents":500}'></upsell-card>)
        params[:installments] = [default_installment_params.merge(id: nil, name: "Flagged email", message:)]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)
        counts_before = [
          workflow.installments.count,
          InstallmentRule.count,
          Upsell.count,
          OfferCode.count,
          WorkflowInstallmentScheduleIntent.count,
          ScheduleWorkflowInstallmentJob.jobs.size,
        ]

        success, errors = service.process

        expect(success).to be(false)
        expect(errors.full_messages.first).to include('The email "Flagged email"')
        expect(
          [
            workflow.installments.count,
            InstallmentRule.count,
            Upsell.count,
            OfferCode.count,
            WorkflowInstallmentScheduleIntent.count,
            ScheduleWorkflowInstallmentJob.jobs.size,
          ]
        ).to eq(counts_before)
        expect(service.saved_installments).to be_empty
      end
    end

    context "when delayed_delivery_time changes" do
      let(:installment) { create(:installment, workflow:, name: "Installment 1", message: "Message 1") }
      let!(:installment_rule) { create(:installment_rule, installment:, delayed_delivery_time: 1.hour.to_i, time_period: "hour") }

      context "when installment has been published" do
        before do
          workflow.update!(published_at: Time.current)
          installment.update!(published_at: workflow.published_at)
        end

        it "locks the rule before publishing its pending cache version" do
          params[:installments] = [default_installment_params.merge(id: installment.external_id, time_duration: 2, time_period: "day")]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
          events = []
          allow_any_instance_of(InstallmentRule).to receive(:lock!).and_wrap_original do |method, *args|
            events << :lock
            method.call(*args)
          end
          allow(InstallmentRule).to receive(:cache_pending_version!).and_wrap_original do |method, **kwargs|
            events << :cache
            method.call(**kwargs)
          end

          service.process

          expect(events).to include(:lock, :cache)
          expect(events.index(:lock)).to be < events.index(:cache)
        end

        it "reschedules that installment" do
          expect(ScheduleWorkflowInstallmentJob).to receive(:perform_async).with(kind_of(String), kind_of(String)).and_call_original

          params[:installments] = [default_installment_params.merge(id: installment.external_id, time_duration: 2, time_period: "day")]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

          expect do
            service.process
          end.to change { installment.reload.installment_rule.delayed_delivery_time }.from(1.hour.to_i).to(2.days.to_i)
             .and change { installment.reload.installment_rule.time_period }.from("hour").to("day")

          expect(WorkflowInstallmentScheduleIntent.sole).to have_attributes(
            installment_id: installment.id,
            rule_version: installment_rule.reload.version,
            old_delayed_delivery_time: 1.hour.to_i
          )
        end

        it "rolls back the schedule intent when a later preview fails" do
          params[:installments] = [
            default_installment_params.merge(
              id: installment.external_id,
              time_duration: 2,
              time_period: "day",
              send_preview_email: true,
            )
          ]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
          allow_any_instance_of(Installment).to receive(:send_preview_email).and_raise(Installment::PreviewEmailError, "Preview failed")

          success, = service.process

          expect(success).to be(false)
          expect(installment_rule.reload).to have_attributes(
            delayed_delivery_time: 1.hour.to_i,
            time_period: "hour",
          )
          expect(WorkflowInstallmentScheduleIntent.count).to eq(0)
          expect(ScheduleWorkflowInstallmentJob.jobs).to be_empty
        end

        it "keeps a pending intent when the fast path returns no job ID" do
          params[:installments] = [default_installment_params.merge(id: installment.external_id, time_duration: 2, time_period: "day")]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
          allow(ScheduleWorkflowInstallmentJob).to receive(:perform_async).and_return(nil)

          expect(service.process).to eq([true, nil])

          expect(installment_rule.reload).to have_attributes(
            delayed_delivery_time: 2.days.to_i,
            time_period: "day"
          )
          expect(WorkflowInstallmentScheduleIntent.pending.sole.installment_id).to eq(installment.id)
        end

        it "does not reschedule that installment if save_action_name is other than 'save'" do
          expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

          params[:installments] = [default_installment_params.merge(id: installment.external_id, time_duration: 2, time_period: "day", send_preview_email: true)]
          params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION

          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

          expect do
            service.process
          end.to change { installment.reload.installment_rule.delayed_delivery_time }.from(1.hour.to_i).to(2.days.to_i)
             .and change { installment.reload.installment_rule.time_period }.from("hour").to("day")
        end
      end

      context "when installment has not been published" do
        it "does not reschedule that installment" do
          expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

          params[:installments] = [default_installment_params.merge(id: installment.external_id, time_duration: 2, time_period: "day")]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

          expect do
            service.process
          end.to change { installment.reload.installment_rule.delayed_delivery_time }.from(1.hour.to_i).to(2.days.to_i)
             .and change { installment.reload.installment_rule.time_period }.from("hour").to("day")
        end
      end
    end

    it "reschedules a newly added installment if the workflow is already published" do
      workflow.publish!

      expect(ScheduleWorkflowInstallmentJob).to receive(:perform_async).with(kind_of(String), kind_of(String)).and_call_original

      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, time_duration: 1, time_period: "hour")]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

      expect do
        service.process
      end.to change { workflow.installments.alive.count }.by(1)

      installment = workflow.installments.alive.last
      expect(installment.installment_rule.delayed_delivery_time).to eq(1.hour.to_i)
      expect(installment.installment_rule.time_period).to eq("hour")
      expect(installment.published_at).to eq(workflow.published_at)
      expect(WorkflowInstallmentScheduleIntent.order(:id).last).to have_attributes(
        installment_id: installment.id,
        rule_version: installment.installment_rule.version,
        old_delayed_delivery_time: nil
      )
    end

    it "does not keep an intent or enqueue a job if a later preview failure rolls back the new installment" do
      published_at = 2.days.ago.change(usec: 0)
      workflow.update!(published_at:, first_published_at: published_at)
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, send_preview_email: true)]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      allow_any_instance_of(Installment).to receive(:send_preview_email).and_raise(Installment::PreviewEmailError, "Preview failed")

      expect do
        success, = service.process
        expect(success).to be(false)
      end.not_to change { workflow.installments.alive.count }
      expect(WorkflowInstallmentScheduleIntent.count).to eq(0)
      expect(ScheduleWorkflowInstallmentJob.jobs).to be_empty
    end

    it "reloads the workflow publish state after locking it" do
      published_at = 2.days.ago.change(usec: 0)
      workflow.update!(published_at:, first_published_at: published_at)
      Workflow.find(workflow.id).update!(published_at: nil)
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid)]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

      expect do
        service.process
      end.to change { workflow.installments.alive.count }.by(1)

      expect(workflow.published_at).to be_nil
      expect(workflow.installments.alive.last.published_at).to be_nil
    end

    context "with a partial save" do
      it "updates only supplied fields from ActionController::Parameters" do
        workflow_published_at = 4.days.ago.change(usec: 0)
        email_published_at = 2.days.ago.change(usec: 0)
        workflow.update!(
          published_at: workflow_published_at,
          first_published_at: workflow_published_at,
          send_to_past_customers: true,
        )
        installment = create(
          :workflow_installment,
          seller:,
          link: product,
          workflow:,
          name: "Original subject",
          message: "Original message",
          published_at: email_published_at,
          send_emails: false,
          shown_on_profile: true,
          workflow_installment_published_once_already: false,
        )
        rule = installment.installment_rule
        rule.update!(delayed_delivery_time: 2.days.to_i, time_period: "day")
        rule_version = rule.version
        attached_file = create(:product_file, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/doc.pdf", link: nil)
        sibling = create(:workflow_installment, seller:, link: product, workflow:, name: "Sibling")
        partial_params = ActionController::Parameters.new(
          save_action_name: Workflow::SAVE_ACTION,
          installments: [ActionController::Parameters.new(id: installment.external_id, message: "Updated message")],
        )
        service = described_class.new(
          seller:,
          params: partial_params,
          workflow:,
          preview_email_recipient:,
          replace_all: false,
        )

        expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

        success, errors = service.process

        expect(success).to be(true)
        expect(errors).to be_nil
        expect(service.saved_installments.sole).to eq(installment)
        expect(installment.reload).to have_attributes(
          name: "Original subject",
          message: "Updated message",
          published_at: email_published_at,
          send_emails: false,
          workflow_installment_published_once_already: false,
        )
        expect(rule.reload).to have_attributes(
          delayed_delivery_time: 2.days.to_i,
          time_period: "day",
          version: rule_version,
        )
        expect(attached_file.reload).to be_alive
        expect(sibling.reload).to be_alive
        expect(workflow.reload).to have_attributes(
          published_at: workflow_published_at,
          first_published_at: workflow_published_at,
          send_to_past_customers: true,
        )
        expect(WorkflowInstallmentScheduleIntent.count).to eq(0)
      end

      it "does not publish the workflow when a partial save supplies the publish action" do
        installment = create(:workflow_installment, seller:, link: product, workflow:, name: "Original subject", message: "Original message")
        params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION
        params[:installments] = [{ id: installment.external_id, message: "Updated message" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)
        result = nil

        expect { result = service.process }.not_to change { workflow.reload.published_at }

        expect(result).to eq([true, nil])
        expect(installment.reload).to have_attributes(message: "Updated message", published_at: nil)
      end

      it "does not unpublish the workflow when a partial save supplies the unpublish action" do
        published_at = 2.days.ago.change(usec: 0)
        workflow.update!(published_at:, first_published_at: published_at)
        installment = create(:workflow_installment, seller:, link: product, workflow:, published_at:, name: "Original subject", message: "Original message")
        params[:save_action_name] = Workflow::SAVE_AND_UNPUBLISH_ACTION
        params[:installments] = [{ id: installment.external_id, message: "Updated message" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)
        result = nil

        expect { result = service.process }.not_to change { workflow.reload.published_at }

        expect(result).to eq([true, nil])
        expect(installment.reload).to have_attributes(message: "Updated message", published_at:)
      end

      it "saves a delay change and schedules it after commit" do
        published_at = 2.days.ago.change(usec: 0)
        workflow.update!(published_at:, first_published_at: published_at)
        installment = create(:workflow_installment, seller:, link: product, workflow:, published_at:, name: "Original subject", message: "Original message")
        rule = installment.installment_rule
        rule.update!(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        params[:installments] = [{ id: installment.external_id, time_duration: 2, time_period: "day" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect(ScheduleWorkflowInstallmentJob).to receive(:perform_async).with(kind_of(String), kind_of(String)).and_call_original

        success, errors = service.process

        expect(success).to be(true)
        expect(errors).to be_nil
        expect(installment.reload).to have_attributes(name: "Original subject", message: "Original message")
        expect(rule.reload).to have_attributes(delayed_delivery_time: 2.days.to_i, time_period: "day")
        expect(WorkflowInstallmentScheduleIntent.sole).to have_attributes(
          installment_id: installment.id,
          rule_version: rule.version,
          old_delayed_delivery_time: 1.hour.to_i,
        )
      end

      it "preserves the delay amount when only the unit changes" do
        installment = create(:workflow_installment, seller:, link: product, workflow:)
        rule = installment.installment_rule
        rule.update!(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        params[:installments] = [{ id: installment.external_id, time_period: "day" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect(service.process).to eq([true, nil])

        expect(rule.reload).to have_attributes(delayed_delivery_time: 1.day.to_i, time_period: "day")
      end

      it "rolls back a delay change and its schedule after a preview failure" do
        published_at = 2.days.ago.change(usec: 0)
        workflow.update!(published_at:, first_published_at: published_at)
        installment = create(:workflow_installment, seller:, link: product, workflow:, published_at:)
        rule = installment.installment_rule
        rule.update!(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        params[:installments] = [
          {
            id: installment.external_id,
            time_duration: 2,
            time_period: "day",
            send_preview_email: true,
          }
        ]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)
        allow_any_instance_of(Installment).to receive(:send_preview_email).and_raise(Installment::PreviewEmailError, "Preview failed")

        success, errors = service.process

        expect(success).to be(false)
        expect(errors.full_messages.first).to eq("Preview failed")
        expect(rule.reload).to have_attributes(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        expect(WorkflowInstallmentScheduleIntent.count).to eq(0)
        expect(ScheduleWorkflowInstallmentJob.jobs).to be_empty
        expect(service.saved_installments).to be_empty
      end

      it "rejects an ID that does not belong to an alive installment" do
        sibling = create(:workflow_installment, seller:, link: product, workflow:, name: "Sibling")
        params[:installments] = [{ id: SecureRandom.uuid, message: "Updated message" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect do
          success, errors = service.process

          expect(success).to be(false)
          expect(errors.full_messages.first).to eq("The email was not found.")
        end.not_to change { workflow.installments.count }

        expect(sibling.reload).to be_alive
        expect(service.saved_installments).to be_empty
      end

      it "does not return installments from a rolled-back batch" do
        installment = create(:workflow_installment, seller:, link: product, workflow:, message: "Original message")
        params[:installments] = [
          { id: installment.external_id, message: "Updated message" },
          default_installment_params.merge(id: nil, message: ""),
        ]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        success, errors = service.process

        expect(success).to be(false)
        expect(errors.full_messages.first).to eq("Please include a message as part of the update.")
        expect(installment.reload.message).to eq("Original message")
        expect(service.saved_installments).to be_empty
        expect(service.old_and_new_installment_id_mapping).to be_empty
      end

      it "creates a draft installment" do
        params[:installments] = [default_installment_params.merge(id: nil)]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

        expect do
          success, errors = service.process

          expect(success).to be(true)
          expect(errors).to be_nil
        end.to change { workflow.installments.alive.count }.by(1)

        installment = service.saved_installments.sole
        expect(installment).to eq(workflow.installments.alive.last)
        expect(installment).to have_attributes(name: "An email", message: "Lorem ipsum", published_at: nil)
        expect(installment.installment_rule).to have_attributes(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        expect(WorkflowInstallmentScheduleIntent.count).to eq(0)
      end

      it "publishes and schedules a new installment on a published workflow" do
        published_at = 2.days.ago.change(usec: 0)
        workflow.update!(published_at:, first_published_at: published_at)
        params[:installments] = [default_installment_params.merge(id: nil)]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)

        expect(ScheduleWorkflowInstallmentJob).to receive(:perform_async).with(kind_of(String), kind_of(String)).and_call_original

        expect do
          success, errors = service.process

          expect(success).to be(true)
          expect(errors).to be_nil
        end.to change { workflow.installments.alive.count }.by(1)

        installment = service.saved_installments.sole
        expect(installment.published_at).to be > workflow.published_at
        expect(installment.workflow_installment_published_once_already).to be(true)
        expect(installment.installment_rule).to have_attributes(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        expect(WorkflowInstallmentScheduleIntent.sole).to have_attributes(
          installment_id: installment.id,
          rule_version: installment.installment_rule.version,
          old_delayed_delivery_time: nil,
        )
      end

      it "does not change send_to_past_customers when the parameter is omitted" do
        workflow.update!(send_to_past_customers: true)
        installment = create(:workflow_installment, seller:, link: product, workflow:)
        installment.installment_rule.update!(delayed_delivery_time: 1.hour.to_i, time_period: "hour")
        params.delete(:send_to_past_customers)
        params[:installments] = [{ id: installment.external_id, message: "Updated message" }]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:, replace_all: false)
        result = nil

        expect { result = service.process }.not_to change { workflow.reload.send_to_past_customers }
        expect(result).to eq([true, nil])
      end
    end

    it "does not reschedule an installment if the delayed_delivery_time does not change" do
      expect(ScheduleWorkflowInstallmentJob).not_to receive(:perform_async)

      installment = create(:installment, workflow:)
      create(:installment_rule, installment:, delayed_delivery_time: 1.hour.to_i, time_period: "hour")
      params[:installments] = [default_installment_params.merge(id: installment.external_id, time_duration: 1, time_period: "hour")]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

      expect do
        service.process
      end.not_to change { installment.reload.installment_rule.delayed_delivery_time }
    end

    it "uses full replacement by default for installments missing from the params" do
      published_at = 1.day.ago.change(usec: 0)
      workflow.update!(published_at:, first_published_at: published_at)
      installment = create(:installment, workflow:, published_at:)
      installment_rule = create(:installment_rule, installment:, delayed_delivery_time: 1.hour)
      previous_rule_version = installment_rule.version
      attached_file = create(:product_file, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/doc.pdf", link: nil)
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect { service.process }.to change { workflow.installments.alive.count }.by(-1)
      expect(installment.reload.deleted_at).to be_present
      expect(installment_rule.reload.version).to eq(previous_rule_version + 1)
      expect(InstallmentRule.cached_version(installment.id)).to eq(previous_rule_version + 1)

      # But keeps the attached file alive
      expect(attached_file.reload.alive?).to be(true)
    end

    it "updates the 'send_to_past_customers' flag only if the workflow is yet to be published" do
      # If the workflow is yet to be published, the 'send_to_past_customers' flag is updated
      params[:send_to_past_customers] = true
      params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect { service.process }.to change { workflow.reload.send_to_past_customers }.from(false).to(true)

      # Since the workflow is already published, the 'send_to_past_customers' flag will be ignored afterwards
      params[:send_to_past_customers] = false
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect { service.process }.not_to change { workflow.reload.send_to_past_customers }
    end

    it "maintains a mapping of old and new installment ids" do
      installment1 = create(:installment, workflow:, name: "Installment 1", message: "Message 1")
      create(:installment, workflow:, name: "Installment 2", message: "Message 2")
      new_installment_temporary_id = SecureRandom.uuid
      params[:installments] = [ActionController::Parameters.new(id: installment1.external_id, name: "Installment 1 (edited)", message: "Updated message"), ActionController::Parameters.new(id: new_installment_temporary_id, name: "Installment 3", message: "Message 3")]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect { service.process }.to change { workflow.installments.alive.count }.by(0)
                                .and change { workflow.installments.count }.by(1)
      expect(service.old_and_new_installment_id_mapping).to eq(
        installment1.external_id => installment1.external_id,
        new_installment_temporary_id => workflow.installments.last.external_id
      )
    end

    it "reports an error instead of raising when the delay overflows the column" do
      # 1000 months: 2_629_746_000 seconds, past the 4-byte limit of delayed_delivery_time.
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, time_duration: 1000, time_period: "month")]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      result = nil

      expect { result = service.process }.to_not change { workflow.installments.count }
      expect(result.first).to be(false)
      expect(result.last.full_messages).to eq([InstallmentRule::OVERFLOW_DELAY_MESSAGE])
      expect(service.saved_installments).to be_empty
    end

    it "reports an error instead of raising when the delay is negative" do
      # -1000 months: -2_629_746_000 seconds, below the 4-byte minimum of delayed_delivery_time.
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, time_duration: -1000, time_period: "month")]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      result = nil

      expect { result = service.process }.to_not change { workflow.installments.count }
      expect(result.first).to be(false)
      expect(result.last.full_messages).to eq(["Delayed delivery time must not be negative"])
      expect(service.saved_installments).to be_empty
    end

    it "does not save installments if there are errors" do
      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, message: "")]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect do
        success, errors = service.process
        expect(success).to be(false)
        expect(errors.full_messages.first).to eq("Please include a message as part of the update.")
      end.to_not change { workflow.installments.alive.count }
      expect(service.errors.full_messages.first).to eq("Please include a message as part of the update.")
    end

    it "does not save installments while publishing if the seller's email is not confirmed" do
      seller.update!(confirmed_at: nil)
      installment = create(:workflow_installment, seller:, link: product, workflow:, name: "Installment 1", message: "Message 1")
      params[:installments] = [
        default_installment_params.merge(id: installment.external_id, name: "Installment 1 (edited)", message: "Updated message", time_duration: 2, time_period: "day", files: []),
        default_installment_params.merge(id: SecureRandom.uuid, message: "Test")
      ]
      params[:save_action_name] = Workflow::SAVE_AND_PUBLISH_ACTION

      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
      expect do
        success, errors = service.process
        expect(success).to be(false)
        expect(errors.full_messages.first).to eq("You have to confirm your email address before you can do that.")
      end.not_to change { workflow.reload.published_at }
      expect(workflow.installments.alive.sole.id).to eq(installment.id)
      expect(installment.reload.name).to eq("Installment 1")
    end

    describe "email preview" do
      context "for an abandoned cart workflow" do
        let(:workflow) { create(:abandoned_cart_workflow, seller:) }

        it "sends preview email" do
          installment = workflow.installments.alive.first
          params[:installments] = [default_installment_params.merge(id: installment.external_id, name: "Updated name", message: "Updated description<product-list-placeholder></product-list-placeholder>", send_preview_email: true)]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)
          expect do
            service.process
          end.to change { installment.reload.name }.from("You left something in your cart").to("Updated name")
         .and change { installment.message }.from("When you're ready to buy, complete checking out.<product-list-placeholder />Thanks!").to("Updated description<product-list-placeholder></product-list-placeholder>")
         .and have_enqueued_mail(CustomerMailer, :abandoned_cart_preview).with(seller.id, installment.id)
        end
      end

      context "for a non-abandoned cart workflow" do
        it "sends preview email" do
          expect(PostSendgridApi).to receive(:process).with(post: an_instance_of(Installment), recipients: [{ email: preview_email_recipient.email }], preview: true)

          installment = create(:installment, workflow:)
          params[:installments] = [default_installment_params.merge(id: installment.external_id, name: "Updated name", send_preview_email: true)]
          service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

          expect { service.process }.to change { installment.reload.name }.from(installment.name).to("Updated name")
        end
      end

      it "does not send preview email if the reciepient hasn't confirmed their email address yet" do
        expect(PostSendgridApi).not_to receive(:process)

        installment = create(:installment, workflow:)
        preview_email_recipient.update!(email: "new@example.com")
        params[:installments] = [default_installment_params.merge(id: installment.external_id, name: "Updated name", send_preview_email: true)]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

        expect { service.process }.to_not change { installment.reload.name }
        expect(service.errors.full_messages.first).to eq("You have to confirm your email address before you can do that.")
      end

      it "does not send preview email if send_preview_email is false" do
        expect(PostSendgridApi).not_to receive(:process)

        installment = create(:installment, workflow:)
        params[:installments] = [default_installment_params.merge(id: installment.external_id, name: "Updated name", send_preview_email: false)]
        service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

        expect { service.process }.to change { installment.reload.name }.from(installment.name).to("Updated name")
      end
    end

    it "processes upsell cards in the installment message" do
      product = create(:product, user: seller, price_cents: 1000)
      message_with_upsell = %(<p>Check out this product:</p><upsell-card productid="#{product.external_id}" discount='{"type":"fixed","cents":500}'></upsell-card>)

      params[:installments] = [default_installment_params.merge(id: SecureRandom.uuid, message: message_with_upsell)]
      service = described_class.new(seller:, params:, workflow:, preview_email_recipient:)

      expect { service.process }.to change { Upsell.count }.by(1)
                               .and change { OfferCode.count }.by(1)
                               .and change { workflow.installments.alive.count }.by(1)

      installment = workflow.installments.alive.last
      expect(installment.message).to include("<upsell-card")

      upsell = Upsell.last
      expect(installment.message).to include("id=\"#{upsell.external_id}\"")
    end
  end
end
