# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let!(:product) { create(:product_with_pdf_file, user: seller) }

  before do
    allow(ErrorNotifier).to receive(:notify)
    sign_in seller
  end

  def probe(label, params, as_json: false)
    ErrorNotifier.instance_variable_set(:@__probe, []) if defined?(RSpec)
    sent = []
    allow(ErrorNotifier).to receive(:notify) { |*a| sent << a }
    if as_json
      put :update, params: params, as: :json
    else
      put :update, params: params
    end
    err = response.parsed_body["error_message"].to_s[0, 90]
    puts "#{label}: status=#{response.status} notify=#{sent.inspect.truncate 120 if false || sent.map { |a| a.map { |x| x.is_a?(Exception) ? "#{x.class}: #{x.message.to_s[0, 70]}" : x.to_s[0, 40] } }.inspect} err=#{err.inspect}"
  rescue => e
    puts "#{label}: RAISED #{e.class}: #{e.message[0, 140]}"
  end

  it "probes" do
    base = { id: product.unique_permalink, name: "P" }
    probe("1 file_attributes keyed form", base.merge(file_attributes: { "0" => { name: "Length" } }))
    probe("2 custom_attributes keyed form", base.merge(custom_attributes: { "0" => { name: "a", value: "b" } }))
    probe("3 variants keyed form", base.merge(variants: { "0" => { name: "A", price_difference_cents: 100 } }))
    probe("4 rich_content keyed form", base.merge(rich_content: { "0" => { title: "T", description: { type: "doc", content: [{ type: "p" }] } } }))
    probe("5 integrations keyed form", base.merge(integrations: { "0" => { discord: { keep_inactive_members: false } } }))
    probe("6 public_files keyed form", base.merge(public_files: { "0" => { id: "x", name: "n", status: { type: "saved" } } }))
    probe("7 tags keyed form", base.merge(tags: { "0" => "x" }))
    probe("8 covers keyed form", base.merge(covers: { "0" => "x" }))
    probe("9 integrations array json", base.merge(integrations: [{ discord: { keep_inactive_members: false } }]), as_json: true)
    probe("9b integrations keyed json", base.merge(integrations: { "0" => { discord: { keep_inactive_members: false } } }), as_json: true)
    probe("10 refund_policy array json", base.merge(refund_policy: [{ max_refund_period_in_days: 30 }], product_refund_policy_enabled: true), as_json: true)
    probe("10b refund_policy keyed json", base.merge(refund_policy: { "0" => { max_refund_period_in_days: 30 } }, product_refund_policy_enabled: true), as_json: true)
    probe("11 installment_plan array json", base.merge(installment_plan: []), as_json: true)
    probe("11b installment_plan keyed json", base.merge(installment_plan: { "0" => { number_of_installments: 3 } }), as_json: true)
    probe("12 call_limitation_info array json", base.merge(call_limitation_info: []), as_json: true)
    probe("12b call_limitation_info keyed json", base.merge(call_limitation_info: { "0" => { maximum_calls_per_day: 3 } }), as_json: true)
    probe("13 cancellation_discount array json", base.merge(cancellation_discount: []), as_json: true)
    probe("13b cancellation_discount keyed json", base.merge(cancellation_discount: { "0" => { discount: { type: "fixed", cents: 100 } } }), as_json: true)
    probe("13c cancellation_discount discount array", base.merge(cancellation_discount: { discount: [] }), as_json: true)
    probe("14 provenance true form", base.merge(rich_content_provenance_version: true))
    probe("15 variants strings json", base.merge(variants: ["x"]), as_json: true)
    probe("15b rich_content strings json", base.merge(rich_content: ["x"]), as_json: true)
    probe("16 rich_content keyed content json", base.merge(rich_content: [{ title: "T", description: { type: "doc", content: { "0" => { type: "p" } } } }]), as_json: true)
    probe("16b rich_content string description json", base.merge(rich_content: [{ title: "T", description: "hello" }]), as_json: true)
    probe("17 files keyed form", base.merge(files: { "0" => { url: "https://example.com/a.txt", name: "a" } }))
    probe("18 public_files status array json", base.merge(public_files: [{ id: "x", name: "n", status: ["saved"] }]), as_json: true)
    probe("18b public_files status keyed json", base.merge(public_files: [{ id: "x", name: "n", status: { "0" => { type: "saved" } } }]), as_json: true)
    probe("19 variants recurrence array json", base.merge(variants: [{ name: "A", price_difference_cents: 100, recurrence_price_values: [{ enabled: true }] }]), as_json: true)
    probe("20 variants rich_content keyed json", base.merge(variants: [{ name: "A", price_difference_cents: 100, rich_content: { "0" => { title: "T", description: { type: "doc", content: [{ type: "p" }] } } } }]), as_json: true)
    probe("20b variants rich_content single json", base.merge(variants: [{ name: "A", price_difference_cents: 100, rich_content: { title: "T", description: { type: "doc", content: [{ type: "p" }] } } }]), as_json: true)
    probe("21 variants integrations array json", base.merge(variants: [{ name: "A", price_difference_cents: 100, integrations: ["discord"] }]), as_json: true)
    probe("21b variants integrations keyed json", base.merge(variants: [{ name: "A", price_difference_cents: 100, integrations: { "0" => { discord: true } } }]), as_json: true)
    probe("22 integrations provider integration_details keyed json", base.merge(integrations: { discord: { keep_inactive_members: false, integration_details: { "0" => { server_id: "0" } } } }), as_json: true)
    probe("23 integrations provider empty json", base.merge(integrations: { discord: {} }), as_json: true)
    probe("24 file_attributes sparse form", base.merge(file_attributes: { "0" => { name: "Length" }, "2" => { name: "Size" } }))
    probe("25 tags hash nested json", base.merge(tags: { "0" => { a: 1 } }), as_json: true)
  end
end
