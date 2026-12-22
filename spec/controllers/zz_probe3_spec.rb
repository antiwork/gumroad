# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }

  before { sign_in seller }

  def probe(label, params, as_json: true, product: nil)
    product ||= create(:product_with_pdf_file, user: seller)
    sent = []
    allow(ErrorNotifier).to receive(:notify) { |*a| sent << a }
    p2 = params.merge(id: product.unique_permalink)
    if as_json
      put :update, params: p2, as: :json
    else
      put :update, params: p2
    end
    msg = sent.map { |a| a.map { |x| x.is_a?(Exception) ? "#{x.class}: #{x.message.to_s[0, 100]} @ #{x.backtrace.grep(/gp2gs\/app/).first(2).map { |l| l.sub(%r{.*/gp2gs/}, "") }.join(" | ")}" : x.to_s[0, 60] } }.inspect
    puts "#{label}: status=#{response.status} notify=#{msg} err=#{response.parsed_body["error_message"].to_s[0, 90].inspect}"
  rescue => e
    puts "#{label}: RAISED #{e.class}: #{e.message[0, 140]}"
  end

  it "probes" do
    call_seller = create(:user, :eligible_for_service_products)
    cp = -> { create(:call_product, user: call_seller) }
    probe("21 variants integrations array", { variants: [{ name: "A", price_difference_cents: 100, integrations: ["discord"] }] })
    probe("21b variants integrations keyed", { variants: [{ name: "A", price_difference_cents: 100, integrations: { "0" => { discord: true } } }] })
    probe("26 rich_content page description keyed root", { rich_content: [{ title: "T", description: { "0" => { type: "doc", content: [{ type: "p" }] } } }] })
    probe("28 rich_content page description nil", { rich_content: [{ title: "T", description: nil }] })
    probe("29 integrations provider scalar", { integrations: { discord: "1" } })
    probe("30 integrations provider bool", { integrations: { discord: true } })
    probe("31 variant rich_content string", { variants: [{ name: "A", price_difference_cents: 100, rich_content: "x" }] })
    probe("32 variant rich_content page desc string", { variants: [{ name: "A", price_difference_cents: 100, rich_content: [{ title: "T", description: "hello" }] }] })
    probe("20 variants rich_content keyed", { variants: [{ name: "A", price_difference_cents: 100, rich_content: { "0" => { title: "T", description: { type: "doc", content: [{ type: "p" }] } } } }] })
    probe("20b variants rich_content single", { variants: [{ name: "A", price_difference_cents: 100, rich_content: { title: "T", description: { type: "doc", content: [{ type: "p" }] } } }] })
    probe("22 integrations provider integration_details keyed", { integrations: { discord: { keep_inactive_members: false, integration_details: { "0" => { server_id: "0" } } } } })
    probe("23 integrations provider empty", { integrations: { discord: {} } })
    probe("33 call_limitation_info array", { call_limitation_info: [] }, product: cp.call)
    probe("33b call_limitation_info keyed", { call_limitation_info: { "0" => { maximum_calls_per_day: 3 } } }, product: cp.call)
    probe("34 availabilities keyed", { availabilities: { "0" => { start_time: "2026-12-23T10:00", end_time: "2026-12-23T11:00" } } }, product: cp.call)
    probe("35 weekly_availability_rules keyed", { weekly_availability_rules: { "0" => { day_of_week: 1, start_time: "09:00", end_time: "17:00" } } }, product: cp.call)
    probe("36 closed_weekly_dates keyed", { closed_weekly_dates: { "0" => "2026-12-27" } }, product: cp.call)
    probe("37 tags string", { tags: "x" })
    probe("37b covers string", { covers: "x" })
    probe("38 variants scalar", { variants: "x" })
    probe("39 rich_content scalar", { rich_content: "x" })
    probe("40 file_attributes scalar form", { file_attributes: "x" }, as_json: false)
    probe("41 section_ids keyed", { section_ids: { "0" => "x" } })
    probe("42 refund_policy string", { refund_policy: "x", product_refund_policy_enabled: true })
    probe("43 installment_plan string", { installment_plan: "x" })
    probe("44 custom_attributes keyed string entries", { custom_attributes: { "0" => "x" } }, as_json: false)
  end
end
