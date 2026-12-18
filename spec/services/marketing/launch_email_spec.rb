# frozen_string_literal: true

require "spec_helper"

describe Marketing::LaunchEmail do
  let(:seller) { create(:user) }
  let(:product) do
    create(:product, user: seller, name: "Gumstein Letters",
                     description: "<p>Ten years of letters from the Andes. Second sentence nobody needs.</p>")
  end
  let(:utm_link) do
    create(:utm_link, seller:, target_resource_type: :product_page, target_resource_id: product.id)
  end

  subject(:launch_email) { described_class.new(product:, seller:, utm_link:) }

  before do
    create(:payment_completed, user: seller)
    # Same convention as the gate's own spec: seeding $100 of real sales is heavier than the
    # predicate needs.
    allow(seller).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
  end

  describe "#installment" do
    it "drafts one audience email that excludes the new product's buyers" do
      expect { launch_email.installment }.to change { seller.installments.count }.by(1)

      installment = launch_email.installment
      expect(installment.installment_type).to eq(Installment::AUDIENCE_TYPE)
      expect(installment.not_bought_products).to eq([product.unique_permalink])
      expect(installment.bought_products).to be_blank
      expect(installment.send_emails?).to eq(true)
      expect(installment.workflow_id).to be_nil
    end

    it "leaves the draft unsent and unscheduled" do
      installment = launch_email.installment

      expect(installment.published_at).to be_nil
      expect(installment.ready_to_publish?).to eq(false)
      expect(installment.installment_rule).to be_nil
      expect(installment.blasts).to be_empty
      expect(installment.has_been_blasted?).to eq(false)
      expect(SendPostBlastEmailsJob.jobs).to be_empty
      expect(PublishScheduledPostJob.jobs).to be_empty
    end

    it "writes the product copy and the launch's tagged link into the body" do
      installment = launch_email.installment

      expect(installment.name).to eq("Gumstein Letters")
      expect(installment.message).to include("Gumstein Letters: Ten years of letters from the Andes.")
      expect(installment.message).not_to include("Second sentence nobody needs")
      expect(installment.message).to include(utm_link.short_url)
    end

    it "reuses the same draft on repeat calls" do
      first = launch_email.installment
      second = described_class.new(product:, seller:, utm_link:).installment

      expect(second).to eq(first)
      expect(seller.installments.alive.count).to eq(1)
    end

    it "creates a unique draft when another seller already used the product name" do
      other_post = create(:audience_installment, name: product.name)
      expect(other_post.slug).to eq("gumstein-letters")

      draft = launch_email.installment

      expect(draft).to be_persisted
      expect(draft.slug).to be_present
      expect(draft.slug).not_to eq(other_post.slug)
      expect(draft.name).to eq(product.name)
      expect(draft.not_bought_products).to eq([product.unique_permalink])
      expect(draft.json_data[described_class::LAUNCH_PRODUCT_KEY]).to eq(product.id)
      expect(described_class.new(product:, seller:, utm_link:).installment).to eq(draft)
      expect(seller.installments.count).to eq(1)
      expect(other_post.reload.slug).to eq("gumstein-letters")
    end

    it "retries a slug taken after FriendlyId checks it without losing the draft" do
      other_post = create(:audience_installment, name: "Another post")
      allow(seller.installments).to receive(:new).and_wrap_original do |build, **attributes|
        build.call(**attributes).tap do |draft|
          collided = false
          allow(draft).to receive(:save!).and_wrap_original do |save|
            unless collided
              # Another product can claim this slug between validation and INSERT,
              # despite the lock on this product.
              draft.valid?
              other_post.update_column(:slug, draft.slug)
              collided = true
            end
            save.call
          end
        end
      end

      draft = launch_email.installment

      expect(draft).to be_persisted
      expect(draft.slug).not_to eq(other_post.reload.slug)
      expect(draft.name).to eq(product.name)
      expect(draft.not_bought_products).to eq([product.unique_permalink])
      expect(draft.json_data[described_class::LAUNCH_PRODUCT_KEY]).to eq(product.id)
      expect(described_class.new(product:, seller:, utm_link:).installment).to eq(draft)
      expect(seller.installments.count).to eq(1)
    end

    it "does not retry a duplicate on an unrelated unique index" do
      error = ActiveRecord::RecordNotUnique.new("Duplicate entry for key 'PRIMARY'")
      allow(seller.installments).to receive(:new).and_wrap_original do |build, **attributes|
        build.call(**attributes).tap { expect(_1).to receive(:save!).once.and_raise(error) }
      end

      expect { launch_email.installment }.to raise_error(error)
      expect(seller.installments.count).to eq(0)
    end

    it "bounds retries if the slug keeps colliding" do
      error = ActiveRecord::RecordNotUnique.new("Duplicate entry for key 'installments.index_installments_on_slug'")
      allow(seller.installments).to receive(:new).and_wrap_original do |build, **attributes|
        build.call(**attributes).tap { expect(_1).to receive(:save!).exactly(4).times.and_raise(error) }
      end

      expect { launch_email.installment }.to raise_error(error)
      expect(seller.installments.count).to eq(0)
    end

    it "keeps a retried slug within the column length for a maximum-length subject" do
      product.update!(name: "a" * 255)
      allow(seller.installments).to receive(:new).and_wrap_original do |build, **attributes|
        build.call(**attributes).tap do |draft|
          attempts = 0
          allow(draft).to receive(:save!).and_wrap_original do |save|
            attempts += 1
            if attempts == 1
              draft.valid?
              raise ActiveRecord::RecordNotUnique, "Duplicate entry for key 'installments.index_installments_on_slug'"
            end
            save.call
          end
        end
      end

      draft = launch_email.installment

      expect(draft).to be_persisted
      expect(draft.slug.length).to eq(255)
      expect(draft.name).to eq(product.name)
    end

    it "does not adopt an audience email the seller wrote with the same product exclusion" do
      theirs = create(:audience_installment, seller:)
      theirs.not_bought_products = [product.unique_permalink]
      theirs.save!

      draft = launch_email.installment

      expect(draft).not_to eq(theirs)
      expect(draft.json_data[described_class::LAUNCH_PRODUCT_KEY]).to eq(product.id)
      expect(described_class.new(product:, seller:, utm_link:).installment).to eq(draft)
    end

    it "does not replace a draft the seller deleted" do
      draft = launch_email.installment
      draft.mark_deleted!

      expect { launch_email.installment }.not_to change { Installment.count }
      expect(launch_email.installment).to be_nil
      expect(launch_email).to be_declined
    end

    it "refreshes the copy of an untouched draft when the product changes" do
      draft = launch_email.installment
      product.update!(description: "<p>A brand new first sentence. Ignored second.</p>")

      expect(launch_email.installment).to eq(draft)
      expect(draft.reload.message).to include("A brand new first sentence.")
    end

    it "leaves a draft the seller rewrote alone" do
      draft = launch_email.installment
      draft.update!(message: "<p>My own words.</p>")
      product.update!(description: "<p>Changed again.</p>")

      expect(launch_email.installment).to eq(draft)
      expect(draft.reload.message).to eq("<p>My own words.</p>")
    end

    it "still recognises a draft the seller renamed, without drafting a second one" do
      draft = launch_email.installment
      draft.update!(name: "A subject of my own")

      expect(launch_email.installment).to eq(draft)
      expect(seller.installments.alive.count).to eq(1)
      expect(draft.reload.name).to eq("A subject of my own")
    end

    it "still recognises the draft after the seller retargets its audience" do
      draft = launch_email.installment
      # The card links straight to the Emails editor, where removing the "has not bought"
      # exclusion is the obvious edit. Matching on the product filter as well would lose the
      # draft here and mint a second launch email beside it.
      draft.update!(not_bought_products: [])

      expect(launch_email.installment).to eq(draft)
      expect(seller.installments.alive.count).to eq(1)
      expect(launch_email.installment.not_bought_products).to be_blank
    end

    it "still recognises the draft the seller moved to another audience type" do
      draft = launch_email.installment
      # The editor's audience selector persists as installment_type, so "Customers only" is no
      # longer an audience-type email. Matching on the type would lose the draft and mint a twin.
      draft.update!(installment_type: Installment::SELLER_TYPE)

      expect(launch_email.installment).to eq(draft)
      expect(seller.installments.alive.count).to eq(1)
    end

    it "does not touch an email the seller has already scheduled" do
      draft = launch_email.installment
      draft.update!(ready_to_publish: true)
      product.update!(description: "<p>Changed after scheduling.</p>")

      expect(launch_email.installment).to eq(draft)
      expect(draft.reload.message).not_to include("Changed after scheduling")
      expect(draft.ready_to_publish?).to eq(true)
    end

    %i[edit schedule publish].each do |seller_action|
      it "preserves a seller #{seller_action} saved after the launch draft was loaded" do
        draft = launch_email.installment
        original_message = draft.message
        product.update!(description: "<p>Changed during the seller's save.</p>")

        allow(launch_email).to receive(:refresh).and_wrap_original do |refresh, stale_draft|
          params = ActionController::Parameters.new(
            installment: {
              name: "Seller subject", message: seller_action == :edit ? "<p>Seller copy.</p>" : original_message,
              installment_type: Installment::AUDIENCE_TYPE, send_emails: seller_action != :publish,
              shown_on_profile: seller_action == :publish, not_bought_products: [],
            },
            to_be_published_at: seller_action == :schedule ? 1.day.from_now.to_s : nil,
            publish: seller_action == :publish,
          )
          save = SaveInstallmentService.new(seller:, installment: Installment.find(draft.id), params:, preview_email_recipient: seller)
          expect(save.process).to eq(true), save.error
          refresh.call(stale_draft)
        end

        result = launch_email.installment

        expect(result.id).to eq(draft.id)
        expect(result.reload.message).to eq(seller_action == :edit ? "<p>Seller copy.</p>" : original_message)
        expect(result.name).to eq("Seller subject")
        expect(result.not_bought_products).to be_blank
        expect(result.ready_to_publish?).to eq(seller_action == :schedule)
        expect(result.published_at.present?).to eq(seller_action == :publish)
        if seller_action == :schedule
          expect(result.installment_rule.to_be_published_at).to be > Time.current
          expect(PublishScheduledPostJob.jobs.size).to eq(1)
        end
        expect(result.blasts).to be_empty
        expect(SendPostBlastEmailsJob.jobs).to be_empty
      end
    end

    it "drafts nothing for a seller who cannot send emails yet" do
      allow(seller).to receive(:sales_cents_total).and_return(0)

      expect { launch_email.installment }.not_to change { Installment.count }
      expect(launch_email.installment).to be_nil
    end

    it "reports no draft instead of raising when the installment cannot be saved" do
      installments = double(alive: Installment.none, where: Installment.none)
      allow(installments).to receive(:new)
        .and_raise(ActiveRecord::RecordInvalid.new(Installment.new))
      allow(seller).to receive(:installments).and_return(installments)

      expect(launch_email.installment).to be_nil
    end
  end

  describe "#recipient_counts" do
    it "counts customers, followers and affiliates separately, both excluding the new product's buyers" do
      expect(AudienceMember).to receive(:filter_count)
        .with(seller_id: seller.id, params: { type: "customer", not_bought_product_ids: [product.id] })
        .and_return(4)
      expect(AudienceMember).to receive(:filter_count)
        .with(seller_id: seller.id, params: { type: "follower", not_bought_product_ids: [product.id] })
        .and_return(2)
      expect(AudienceMember).to receive(:filter_count)
        .with(seller_id: seller.id, params: { type: "affiliate", not_bought_product_ids: [product.id] })
        .and_return(1)
      expect(AudienceMember).to receive(:filter_count)
        .with(seller_id: seller.id, params: { not_bought_product_ids: [product.id] })
        .and_return(7)

      expect(launch_email.recipient_counts).to eq(customers: 4, followers: 2, affiliates: 1, total: 7)
    end

    context "with saved draft filters", :elasticsearch_wait_for_refresh do
      let!(:draft) { launch_email.installment }

      before do
        create(:audience_member, seller:, purchases: [{ product_id: product.id, price_cents: 500 }], follower: {})
        create(:audience_member, seller:, purchases: [{ product_id: product.id, price_cents: 200 }])
        create(:audience_member, seller:, follower: {})
        create(:audience_member, seller:, affiliates: [{ product_id: product.id }])
        index_model_records(AudienceMember)
      end

      it "counts launch buyers after the seller removes the exclusion" do
        draft.update!(not_bought_products: [])

        counts = described_class.new(product:, seller:, utm_link:).recipient_counts

        expect(counts).to eq(customers: 2, followers: 2, affiliates: 1, total: 4)
        expect(counts[:total]).to eq(draft.audience_members_count)
      end

      it "applies saved purchase and amount filters to every segment" do
        draft.update!(not_bought_products: [], bought_products: [product.unique_permalink], paid_more_than_cents: 300)

        counts = described_class.new(product:, seller:, utm_link:).recipient_counts

        expect(counts).to eq(customers: 1, followers: 1, affiliates: 0, total: 1)
        expect(counts[:total]).to eq(draft.audience_members_count)
      end

      { Installment::SELLER_TYPE => { customers: 2, followers: 0, affiliates: 0, total: 2 },
        Installment::FOLLOWER_TYPE => { customers: 0, followers: 2, affiliates: 0, total: 2 },
        Installment::AFFILIATE_TYPE => { customers: 0, followers: 0, affiliates: 1, total: 1 } }.each do |type, expected|
        it "keeps segment counts inside the saved #{type} audience" do
          draft.update!(not_bought_products: [], installment_type: type)

          counts = described_class.new(product:, seller:, utm_link:).recipient_counts

          expect(counts).to eq(expected)
          expect(counts[:total]).to eq(draft.audience_members_count)
        end
      end
    end

    it "takes the total from the draft's own filters once it exists" do
      launch_email.installment.update!(not_bought_products: [], bought_products: [product.unique_permalink])
      allow(AudienceMember).to receive(:filter_count).and_return(1)
      allow(AudienceMember).to receive(:filter_count)
        .with(seller_id: seller.id, params: { bought_product_ids: [product.id] }).and_return(9)

      expect(launch_email.recipient_counts).to eq(customers: 1, followers: 1, affiliates: 1, total: 9)
    end

    it "withholds the counts of a behavior-filtered draft below the floor" do
      launch_email.installment.update!(opened_post_id: "a-post")
      allow(AudienceMember).to receive(:filter_count).and_return(Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE - 1)

      expect(launch_email.recipient_counts).to eq(customers: nil, followers: nil, affiliates: nil, total: nil)
    end

    it "withholds the counts of a behavior-filtered draft that leaves out fewer than the floor" do
      launch_email.installment.update!(opened_post_id: "a-post")
      allow(AudienceMember).to receive(:filter_count) do |params:, **|
        params.key?(:include_emails) ? 9 : 9 + Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE - 1
      end

      expect(launch_email.recipient_counts).to eq(customers: nil, followers: nil, affiliates: nil, total: nil)
    end

    it "reads a behavior filter's engagement once for saving the draft and all its counts" do
      opened_post = create(:audience_post, :published, seller:)
      draft = launch_email.installment
      allow(AudienceMember).to receive(:filter_count).and_return(0)
      expect(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).once.and_return([])

      draft.update!(opened_post_id: opened_post.external_id)
      launch_email.recipient_counts
    end

    it "shows the counts of a behavior-filtered draft at the floor" do
      launch_email.installment.update!(opened_post_id: "a-post")
      allow(AudienceMember).to receive(:filter_count).and_return(Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE)
      allow(AudienceMember).to receive(:filter_count).with(seller_id: seller.id, params: hash_excluding(:type)).and_return(9)

      expect(launch_email.recipient_counts)
        .to eq(customers: Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE,
               followers: Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE,
               affiliates: Installment::MINIMUM_BEHAVIOR_SEGMENT_SIZE,
               total: 9)
    end
  end
end
