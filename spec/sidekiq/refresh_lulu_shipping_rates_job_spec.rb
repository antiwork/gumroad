# frozen_string_literal: true

require "spec_helper"

describe RefreshLuluShippingRatesJob do
  let(:edition) { create(:lulu_edition, :passed) }
  let(:user) { edition.base_variant.owning_product.user }
  let(:rates) { { "cost_cents_by_country" => { "US" => 900 }, "shipping_cents_by_destination" => { "US" => [700] } } }
  let(:service) { instance_double(Lulu::ShippingRates, quote: rates) }

  before do
    %i[printed_editions lulu_printing].each { Feature.activate_user(_1, user) }
    edition.base_variant.update!(is_printed_edition: true)
    allow(Lulu::ShippingRates).to receive(:new).and_return(service)
  end

  it "starts a run for each edition with pages that passed" do
    create(:lulu_edition)

    described_class.new.perform

    expect(described_class.jobs.map { _1["args"] }).to eq([[edition.id]])
  end

  it "fills in missing rates for an edition that passed before shipping quotes" do
    edition.update!(shipping_cents_by_destination: nil)

    described_class.new.perform(edition.id)

    expect(edition.reload.shipping_cents_to("US", quantity: 1)).to eq(700)
  end

  it "saves the new rates and starts no new check" do
    expect { described_class.new.perform(edition.id) }.not_to change { edition.reload.revision }

    expect(edition.reload).to have_attributes(rates)
  end

  it "saves nothing when the seller changed the edition during the calls" do
    allow(service).to receive(:quote) do
      LuluEdition.find(edition.id).change!(interior_url: "#{S3_BASE_URL}attachments/seller/other/original/new.pdf")
      rates
    end

    described_class.new.perform(edition.id)

    expect(edition.reload.shipping_cents_by_destination).to be_nil
  end

  it "keeps the old rates when Lulu is down" do
    allow(service).to receive(:quote).and_raise(Lulu::Api::TemporaryError)

    expect { described_class.new.perform(edition.id) }.to raise_error(Lulu::Api::TemporaryError)
    expect(edition.reload.shipping_cents_by_destination["US"]).to eq([629, 767])
  end

  it "asks Lulu nothing when the version is not printed by Lulu now, or is gone" do
    Feature.deactivate_user(:lulu_printing, user)

    [edition.id, 0].each { described_class.new.perform(_1) }

    expect(Lulu::ShippingRates).not_to have_received(:new)
  end
end
