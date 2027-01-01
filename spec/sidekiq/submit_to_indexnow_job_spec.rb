# frozen_string_literal: true

require "spec_helper"

describe SubmitToIndexnowJob do
  let(:key) { "a" * 32 }
  let(:seller) { create(:compliant_user) }
  let(:product) { create(:product, user: seller) }

  before do
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("INDEXNOW_KEY").and_return(key)
  end

  it "submits the product URLs to the IndexNow API" do
    stub = stub_request(:post, described_class::ENDPOINT)
      .with(
        headers: { "Content-Type" => "application/json; charset=utf-8" },
        body: hash_including(
          "host" => URI(product.long_url).host,
          "key" => key,
          "urlList" => [product.long_url]
        )
      )
      .to_return(status: 200)

    described_class.new.perform([product.id])

    expect(stub).to have_been_requested
  end

  it "deduplicates URLs before submitting" do
    stub = stub_request(:post, described_class::ENDPOINT)
      .with(body: hash_including("urlList" => [product.long_url]))
      .to_return(status: 200)

    described_class.new.perform([product.id, product.id])

    expect(stub).to have_been_requested
  end

  it "logs the response code and URL count" do
    stub_request(:post, described_class::ENDPOINT).to_return(status: 202)

    expect(Rails.logger).to receive(:info).with("SubmitToIndexnowJob response=202 urls=1")

    described_class.new.perform([product.id])
  end

  context "when the key is not configured" do
    let(:key) { nil }

    it "does not submit anything" do
      described_class.new.perform([product.id])

      expect(WebMock).not_to have_requested(:post, described_class::ENDPOINT)
    end
  end

  context "when no products are found" do
    it "does not submit anything" do
      described_class.new.perform([])

      expect(WebMock).not_to have_requested(:post, described_class::ENDPOINT)
    end
  end

  context "when a product uses a seller subdomain" do
    it "submits using the seller's host with a matching keyLocation" do
      product_uri = URI(product.long_url)
      seller_host = product_uri.host

      stub = stub_request(:post, described_class::ENDPOINT)
        .with(body: hash_including(
          "host" => seller_host,
          "keyLocation" => "#{product_uri.scheme}://#{product_uri.authority}/#{key}.txt",
          "urlList" => [product.long_url]
        ))
        .to_return(status: 200)

      described_class.new.perform([product.id])

      expect(stub).to have_been_requested
      expect(seller_host).not_to eq(DOMAIN)
    end
  end

  context "when the IndexNow API responds with a failure status" do
    it "raises so Sidekiq retries the job" do
      stub_request(:post, described_class::ENDPOINT).to_return(status: 503)

      expect { described_class.new.perform([product.id]) }.to raise_error(/IndexNow submission failed: 503/)
    end
  end

  context "when the IndexNow API responds with 429" do
    before { stub_request(:post, described_class::ENDPOINT).to_return(status: 429) }

    it "uses Retry-After for the affected host and continues submitting other hosts" do
      other = create(:product, user: create(:compliant_user))
      limited = stub_request(:post, described_class::ENDPOINT)
        .with(body: hash_including("host" => URI(product.long_url).host))
        .to_return(status: 429, headers: { "Retry-After" => "120" })
      accepted = stub_request(:post, described_class::ENDPOINT)
        .with(body: hash_including("host" => URI(other.long_url).host))
        .to_return(status: 200)

      described_class.new.perform([product.id])
      described_class.new.perform([product.id, other.id])

      expect(limited).to have_been_requested.once
      expect(accepted).to have_been_requested.once
      expect($redis.ttl(RedisKey.indexnow_rate_limited(URI(product.long_url).host))).to be_within(3).of(120)
    end

    it "respects a wait of more than one day" do
      stub_request(:post, described_class::ENDPOINT).to_return(status: 429, headers: { "Retry-After" => "172800" })
      described_class.new.perform([product.id])
      expect($redis.ttl(RedisKey.indexnow_rate_limited(URI(product.long_url).host))).to be_within(3).of(172800)
    end

    it "honors an HTTP date past the next midnight" do
      travel_to(Time.utc(2026, 12, 31, 23, 59)) do
        stub_request(:post, described_class::ENDPOINT).to_return(status: 429, headers: { "Retry-After" => 5.minutes.from_now.httpdate })

        described_class.new.perform([product.id])

        expect($redis.ttl(RedisKey.indexnow_rate_limited(URI(product.long_url).host))).to be_within(3).of(300)
      end
    end

    it "falls back to the daily limit for an invalid Retry-After header" do
      stub_request(:post, described_class::ENDPOINT).to_return(status: 429, headers: { "Retry-After" => "unknown" })
      described_class.new.perform([product.id])
      expect($redis.ttl(RedisKey.indexnow_quota_exhausted)).to be_positive
    end

    it "stops submitting until midnight UTC instead of raising for a retry" do
      travel_to(Time.utc(2026, 12, 31, 5)) do
        expect { described_class.new.perform([product.id]) }.not_to raise_error
        described_class.new.perform([product.id])
      end

      expect(WebMock).to have_requested(:post, described_class::ENDPOINT).once
      expect($redis.ttl(RedisKey.indexnow_quota_exhausted)).to be_within(5).of(19.hours.to_i)
    end
  end

  context "when the seller is not proven yet" do
    let(:seller) { create(:user) }

    it "does not submit their products" do
      described_class.new.perform([product.id])

      expect(WebMock).not_to have_requested(:post, described_class::ENDPOINT)
    end

    it "submits a removal even after the seller loses eligibility" do
      seller.mark_compliant!(author_name: "Reviewer")
      stub = stub_request(:post, described_class::ENDPOINT).to_return(status: 200)
      described_class.new.perform([product.id])
      seller.update!(user_risk_state: "not_reviewed")
      product.update!(deleted_at: Time.current)
      described_class.new.perform([product.id])
      expect(stub).to have_been_requested.twice
    end

    it "uses the compliance history for pages submitted before the marker existed" do
      seller.comments.create!(comment_type: Comment::COMMENT_TYPE_COMPLIANT, content: "Approved", author_id: GUMROAD_ADMIN_ID)
      product.update!(deleted_at: Time.current)
      stub = stub_request(:post, described_class::ENDPOINT).to_return(status: 200)
      described_class.new.perform([product.id])
      expect(stub).to have_been_requested
    end

    it "does not interrupt checkout if the enqueue fails" do
      purchase = build(:purchase, link: product, seller:)
      allow(SubmitSellerToIndexnowJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError), seller_id: seller.id)
      expect { purchase.submit_products_after_first_sale }.not_to raise_error
    end

    it "keeps a paid order successful even when reporting an enqueue failure fails" do
      purchase = build(:purchase, link: product, seller:)
      allow(SubmitSellerToIndexnowJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify).and_raise("Unavailable")
      expect { purchase.submit_products_after_first_sale }.not_to raise_error
    end

    it "does not interrupt approval if the queue and the error reporter both fail" do
      allow(SubmitSellerToIndexnowJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      allow(ErrorNotifier).to receive(:notify).and_raise("Unavailable")
      expect { seller.mark_compliant!(author_name: "Reviewer") }.not_to raise_error
      expect(seller.reload).to be_compliant
    end

    it "does not let a stale approval suppress the first paid sale" do
      product
      described_class.jobs.clear
      SubmitSellerToIndexnowJob.new.perform(seller.id)
      expect(described_class.jobs).to be_empty

      create(:purchase, link: product, price_cents: 100)
      SubmitSellerToIndexnowJob.drain
      expect(described_class.jobs.pluck("args")).to eq([[[product.id]]])
    end

    it "skips removals for sellers who were never eligible" do
      product.update!(deleted_at: Time.current)
      described_class.new.perform([product.id])
      expect(WebMock).not_to have_requested(:post, described_class::ENDPOINT)
    end

    it "queues the seller's live products once on the first paid sale" do
      other = create(:product, user: seller)
      create(:product, user: seller, purchase_disabled_at: Time.current)
      product
      described_class.jobs.clear
      SubmitSellerToIndexnowJob.jobs.clear
      first = create(:purchase, link: product, price_cents: 100)
      second = create(:purchase, link: other, price_cents: 100)
      expect(SubmitSellerToIndexnowJob.jobs.pluck("args")).to eq([[seller.id, first.id], [seller.id, second.id]])
      expect(described_class.jobs).to be_empty
      SubmitSellerToIndexnowJob.drain
      expect(described_class.jobs.flat_map { _1["args"].first }).to match_array([product.id, other.id])
    end

    it "does not queue the products again on a later paid sale" do
      create(:purchase, link: product, price_cents: 100, created_at: 2.days.ago)
      later = create(:purchase, link: product, price_cents: 100)
      described_class.jobs.clear
      $redis.del(RedisKey.indexnow_seller_submission(seller.id))

      SubmitSellerToIndexnowJob.new.perform(seller.id, later.id)

      expect(described_class.jobs).to be_empty
    end

    it "queues the products on the first paid sale after free and failed ones" do
      create(:free_purchase, link: product)
      create(:failed_purchase, link: product, price_cents: 100)
      first_paid = create(:purchase, link: product, price_cents: 100)
      described_class.jobs.clear

      SubmitSellerToIndexnowJob.new.perform(seller.id, first_paid.id)

      expect(described_class.jobs.pluck("args")).to eq([[[product.id]]])
    end

    it "looks up earlier paid sales through the seller's index" do
      purchase = create(:purchase, link: product, price_cents: 100)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("FROM `purchases`") }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        SubmitSellerToIndexnowJob.new.perform(seller.id, purchase.id)
      end

      expect(queries).to contain_exactly(
        a_string_matching(/FORCE INDEX\(`index_purchases_on_seller_id_and_purchase_state_and_created_at`\).*ORDER BY .*`created_at` DESC LIMIT 1/)
      )
    end

    it "submits only once if two first sales commit out of ID order" do
      earlier = create(:purchase_in_progress, link: product, seller:, price_cents: 100)
      described_class.jobs.clear
      SubmitSellerToIndexnowJob.jobs.clear
      create(:purchase, link: product, price_cents: 100)
      SubmitSellerToIndexnowJob.drain
      earlier.update!(purchase_state: "successful")
      SubmitSellerToIndexnowJob.drain
      expect(described_class.jobs.pluck("args")).to eq([[[product.id]]])
    end

    it "still submits the products when approval follows the sale before the job runs" do
      product
      described_class.jobs.clear
      SubmitSellerToIndexnowJob.jobs.clear
      create(:purchase, link: product, price_cents: 100)
      seller.reload.mark_compliant!(author_name: "Reviewer")
      SubmitSellerToIndexnowJob.drain
      expect(described_class.jobs.pluck("args")).to eq([[[product.id]]])
    end

    it "keeps the sale notification when the purchase saves again before commit" do
      purchase = create(:purchase_in_progress, link: product, seller:, price_cents: 100)
      Purchase.transaction do
        purchase.update!(purchase_state: "successful")
        purchase.update!(is_bundle_purchase: true)
      end
      expect(SubmitSellerToIndexnowJob).to have_enqueued_sidekiq_job(seller.id, purchase.id)
    end

    it "queues the products when the seller becomes compliant without a sale" do
      product
      described_class.jobs.clear
      seller.mark_compliant!(author_name: "Reviewer")
      expect(SubmitSellerToIndexnowJob).to have_enqueued_sidekiq_job(seller.id)
    end

    it "submits their products once they have a non-free sale" do
      create(:purchase, link: product, price_cents: 100)
      stub = stub_request(:post, described_class::ENDPOINT).to_return(status: 200)

      described_class.new.perform([product.id])

      expect(stub).to have_been_requested
    end
  end

  it "requests a recrawl when the seller hides or restores a live page in search" do
    product
    described_class.jobs.clear
    stub = stub_request(:post, described_class::ENDPOINT).to_return(status: 200)
    Link.transaction do
      product.update!(exclude_from_search: true)
      product.update!(max_purchase_count: 42)
    end
    described_class.drain
    expect(stub).to have_been_requested.once
    product.update!(exclude_from_search: false)
    described_class.drain
    expect(stub).to have_been_requested.twice
  end

  it "does not submit a live product that is excluded from search" do
    product.update!(exclude_from_search: true)

    described_class.new.perform([product.id])

    expect(WebMock).not_to have_requested(:post, described_class::ENDPOINT)
  end

  it "submits a removed product so search engines drop it" do
    product.update!(deleted_at: Time.current)
    stub = stub_request(:post, described_class::ENDPOINT)
      .with(body: hash_including("urlList" => [product.long_url]))
      .to_return(status: 200)

    described_class.new.perform([product.id])

    expect(stub).to have_been_requested
  end
end
