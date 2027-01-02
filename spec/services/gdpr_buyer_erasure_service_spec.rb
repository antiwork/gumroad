# frozen_string_literal: true

require "spec_helper"

describe GdprBuyerErasureService, :elasticsearch_wait_for_refresh do
  let(:admin) { create(:user) }

  it "removes the guest's checkout page views and leaves other visitors' alone" do
    create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-erase-guid")
    %w[buyer-erase-guid buyer-keep-guid].each do |guid|
      EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: guid })
    end

    service = described_class.new("guest@example.com", performed_by: admin)
    service.perform!

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    left = EsClient.search(index: CheckoutPageView.index_name, body: { query: { terms: { browser_guid: %w[buyer-erase-guid buyer-keep-guid] } } })["hits"]["hits"].map { _1["_source"]["browser_guid"] }
    expect(left).to eq(["buyer-keep-guid"])
    expect(service.counts[:checkout_page_views]).to eq(1)
  end

  it "clears the gifts the guest gave, and the recipient's copy of their checkout does not make their device a shared one" do
    gift = create(:gift, gifter_email: "guest@example.com", giftee_email: "recipient@example.com", gift_note: "Happy birthday")
    create(:free_purchase, :gift_sender, gift_given: gift, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-gift-guid")
    recipient_purchase = create(:free_purchase, :gift_receiver, gift_received: gift, purchaser: nil, email: "recipient@example.com", browser_guid: "buyer-gift-guid", ip_address: "10.0.0.1")
    EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: "buyer-gift-guid" })

    service = described_class.new("guest@example.com", performed_by: admin)
    service.perform!

    expect(gift.reload).to have_attributes(gifter_email: a_string_ending_with("@deleted.gumroad.com"), giftee_email: "recipient@example.com", gift_note: nil)
    expect(recipient_purchase.reload).to have_attributes(email: "recipient@example.com", ip_address: nil, browser_guid: nil)
    expect(service.counts).to include(gifts_as_gifter: 1, gift_purchases: 1, checkout_page_views: 1)
  end

  it "deletes the devices on the guest's license keys" do
    create(:license_device, license: create(:license, purchase: create(:free_purchase, purchaser: nil, email: "guest@example.com")))
    device_of_another_buyer = create(:license_device)

    service = described_class.new("guest@example.com", performed_by: admin)
    service.perform!

    expect(LicenseDevice.all).to eq([device_of_another_buyer])
    expect(service.counts[:license_devices]).to eq(1)
  end

  it "deletes an imported guest's devices even on a retry after the address changed" do
    product = create(:product, is_licensed: true)
    guest = create(:imported_customer, link: product, email: "guest@example.com")
    other = create(:imported_customer, link: product)
    create(:license_device, license: guest.license)
    other_device = create(:license_device, license: other.license)

    allow_any_instance_of(described_class).to receive(:delete_license_devices!).and_raise(ActiveRecord::StatementTimeout)
    expect(described_class.new(guest.email, performed_by: admin).perform![:skipped]).to eq([:license_devices])
    expect(guest.reload.email).not_to eq("guest@example.com")

    allow_any_instance_of(described_class).to receive(:delete_license_devices!).and_call_original
    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(LicenseDevice.all).to eq([other_device])
    expect(result[:counts][:license_devices]).to eq(1)
  end

  it "deletes the guest's views on a rerun after the first run could not reach the index" do
    create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-rerun-guid")
    EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: "buyer-rerun-guid" })

    allow(CheckoutPageView).to receive(:erase!).and_raise(Faraday::ConnectionFailed, "elasticsearch down")
    expect { described_class.new("guest@example.com", performed_by: admin).perform! }.to raise_error(Faraday::ConnectionFailed)

    allow(CheckoutPageView).to receive(:erase!).and_call_original
    described_class.new("guest@example.com", performed_by: admin).perform!

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    expect(EsClient.search(index: CheckoutPageView.index_name, body: { query: { terms: { browser_guid: %w[buyer-rerun-guid] } } })["hits"]["hits"]).to be_empty
  end

  it "retries a browser GUID step a timed-out run could not reach, on a rerun" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-timeout-guid")
    EsClient.index(index: CheckoutPageView.index_name, id: SecureRandom.uuid, body: { product_id: 1, seller_id: 2, timestamp: Time.current.iso8601, browser_guid: "buyer-timeout-guid" })

    allow(CheckoutPageView).to receive(:erase!).and_raise(ActiveRecord::StatementTimeout, "timed out")
    first_run = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(first_run[:skipped]).to eq([:checkout_page_views])
    expect(purchase.reload.browser_guid).to be_nil
    expect(purchase.reload.json_data[Purchase::GDPR_BROWSER_GUIDS_KEY]).to eq(["buyer-timeout-guid"])

    allow(CheckoutPageView).to receive(:erase!).and_call_original
    described_class.new("guest@example.com", performed_by: admin).perform!

    EsClient.indices.refresh(index: CheckoutPageView.index_name)
    expect(EsClient.search(index: CheckoutPageView.index_name, body: { query: { terms: { browser_guid: %w[buyer-timeout-guid] } } })["hits"]["hits"]).to be_empty
    # The run that finished the step drops the copy, so nothing is left to retry. Read the column
    # itself: the json_data reader answers {} for a NULL column.
    expect(Purchase.where(id: purchase.id).pick(:json_data)).to be_nil
  end

  it "leaves no browser GUID copy behind on a run that finishes every GUID step" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-clean-guid")

    described_class.new("guest@example.com", performed_by: admin).perform!

    expect(purchase.reload.browser_guid).to be_nil
    expect(Purchase.where(id: purchase.id).pick(:json_data).to_h).not_to have_key(Purchase::GDPR_BROWSER_GUIDS_KEY)
  end

  it "retries the discover searches a timed-out run could not reach, on a rerun" do
    create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-search-guid")
    search = DiscoverSearch.create!(query: "art", ip_address: "1.2.3.4", browser_guid: "buyer-search-guid")

    runs = 0
    allow_any_instance_of(described_class).to receive(:anonymize_discover_searches!).and_wrap_original do |original, *args|
      runs += 1
      raise ActiveRecord::StatementTimeout, "timed out" if runs == 1
      original.call(*args)
    end

    first_run = described_class.new("guest@example.com", performed_by: admin).perform!
    expect(first_run[:skipped]).to eq([:discover_searches])
    expect(search.reload.browser_guid).to eq("buyer-search-guid")

    described_class.new("guest@example.com", performed_by: admin).perform!

    expect(search.reload.browser_guid).to be_nil
    expect(search.reload.ip_address).to be_nil
  end

  it "records a skip rather than a clean run when a retry copy exists but holds no GUID" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-empty-guid")
    # The shape a run leaves when the row had no room in json_data for the GUIDs: the column is already
    # nulled and the retry key is there but empty.
    purchase.update_columns(browser_guid: nil, json_data: { Purchase::GDPR_BROWSER_GUIDS_KEY => [] })

    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(result[:skipped]).to include(:browser_guid_snapshot)
  end

  it "writes no retry copy at all when even an empty one would not fit the row" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-wide-guid")
    # Other keys alone take the row to within 16 characters of the column, and the copy costs 44 even
    # with no GUID in it. MySQL truncates on write, so the row must be left exactly as it was.
    wide = { "pad" => "x" * 4_070 }
    purchase.update_columns(json_data: wide)

    allow(CheckoutPageView).to receive(:erase!).and_raise(ActiveRecord::StatementTimeout, "timed out")
    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(result[:skipped]).to include(:checkout_page_views, :browser_guid_snapshot)
    expect(Purchase.where(id: purchase.id).pick(:json_data)).to eq(wide)
  end

  it "keeps a partial copy, records the drop, and says in the seller note how many GUIDs were lost" do
    purchases = 3.times.map do |index|
      create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-part-#{index}".ljust(36, "0"))
    end
    # Room for one 36-character GUID beside these keys, not for all three, on every row the buyer has.
    purchases.each { |purchase| purchase.update_columns(json_data: { "pad" => "x" * 4_000 }) }

    allow(CheckoutPageView).to receive(:erase!).and_raise(ActiveRecord::StatementTimeout, "timed out")
    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(result[:skipped]).to include(:browser_guid_snapshot)
    kept = purchases.flat_map do |purchase|
      json_data = JSON.parse(Purchase.where(id: purchase.id).pick(:json_data).to_json)
      Array(json_data[Purchase::GDPR_BROWSER_GUIDS_KEY])
    end
    expect(kept.uniq.size).to eq(1)

    note = purchases.first.link.user.comments.find { |comment| comment.content.include?("GDPR buyer erasure performed") }
    expect(note.content).to include("2 of the guest's 3 browser GUIDs")
  end

  it "warns once per run about dropped GUIDs, not once per purchase row" do
    purchases = 3.times.map do |index|
      create(:free_purchase, purchaser: nil, email: "guest@example.com", browser_guid: "buyer-warn-#{index}".ljust(36, "0"))
    end
    purchases.each { |purchase| purchase.update_columns(json_data: { "pad" => "x" * 4_000 }) }

    allow(CheckoutPageView).to receive(:erase!).and_raise(ActiveRecord::StatementTimeout, "timed out")
    warnings = []
    allow(Rails.logger).to receive(:warn) { |message| warnings << message }
    described_class.new("guest@example.com", performed_by: admin).perform!

    expect(warnings.grep(/retry snapshot/).size).to eq(1)
  end

  it "names the print job that holds the guest's address at Lulu, also when the book was a gift" do
    job = create(:lulu_print_job, :sent, lulu_id: "389553")
    received = create(:free_purchase, :gift_receiver, link: job.purchase.link, purchaser: nil, email: "guest@example.com")
    create(:gift, gifter_purchase: job.purchase, giftee_purchase: received, giftee_email: "guest@example.com")

    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(result[:external_cleanup_needed]).to eq(["Lulu (print jobs 389553)"])
    expect(received.seller.comments.last.content).to include("External cleanup required: Lulu (print jobs 389553).")
  end

  it "asks for no cleanup at Lulu when the guest bought no printed copy" do
    purchase = create(:free_purchase, purchaser: nil, email: "guest@example.com")

    result = described_class.new("guest@example.com", performed_by: admin).perform!

    expect(result[:external_cleanup_needed]).to eq([])
    expect(purchase.seller.comments.last.content).not_to include("External cleanup")
  end
end
