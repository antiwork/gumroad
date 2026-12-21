# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user, :eligible_for_service_products) }
  let(:product) { create(:call_product, user: seller) }
  let(:variants) do
    product.alive_variants.map do |variant|
      { id: variant.external_id, name: variant.name, description: variant.description,
        price_difference_cents: variant.price_difference_cents, duration_in_minutes: variant.duration_in_minutes }
    end
  end

  before { sign_in seller }

  it "saves weekly rules and closed dates without deleting dated hours" do
    dated = product.call_availabilities.create!(start_time: 1.day.from_now, end_time: 2.days.from_now)

    post :update, params: {
      id: product.unique_permalink,
      variants:,
      weekly_availability_rules: [{ day_of_week: 0, start_time: "09:00", end_time: "17:00" }],
      closed_weekly_dates: ["2026-12-27"],
    }

    expect(response.status).to eq(200), response.parsed_body["error_message"]
    expect(product.call_availability_rules.reload.pluck(:day_of_week, :start_time, :end_time)).to eq([[0, "09:00", "17:00"]])
    expect(product.call_availability_exceptions.reload.pluck(:date)).to eq([Date.new(2026, 12, 27)])
    expect(product.call_availabilities.reload).to contain_exactly(dated)
  end

  it "preserves existing weekly rules when an older editor omits them" do
    rule = create(:call_availability_rule, call: product, day_of_week: 1, start_time: "09:00", end_time: "17:00")

    post :update, params: { id: product.unique_permalink, name: "Updated call", variants: }

    expect(response.status).to eq(200)
    expect(product.call_availability_rules.reload).to contain_exactly(rule)
  end

  it "rejects an invalid interval without removing the existing rule" do
    rule = create(:call_availability_rule, call: product, day_of_week: 1, start_time: "09:00", end_time: "17:00")

    post :update, params: {
      id: product.unique_permalink,
      variants:,
      weekly_availability_rules: [{ day_of_week: 1, start_time: "18:00", end_time: "09:00" }],
    }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(product.call_availability_rules.reload).to contain_exactly(rule)
  end

  it "rejects an invalid closed date" do
    post :update, params: {
      id: product.unique_permalink,
      variants:,
      closed_weekly_dates: ["2026-02-31"],
    }

    expect(response.status).to eq(422)
    expect(product.call_availability_exceptions.reload).to be_empty
  end
end
