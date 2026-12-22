# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let!(:product) { create(:product_with_pdf_file, user: seller) }

  before { sign_in seller }

  def probe(label, params, as_json: true)
    sent = []
    allow(ErrorNotifier).to receive(:notify) { |*a| sent << a }
    if as_json
      put :update, params: params, as: :json
    else
      put :update, params: params
    end
    msg = sent.map { |a| a.map { |x| x.is_a?(Exception) ? "#{x.class}: #{x.message.to_s[0, 100]} @ #{x.backtrace.grep(/gp2gs\/app/).first(3).map { |l| l.sub(%r{.*/gp2gs/}, "") }.join(" | ")}" : x.to_s[0, 40] } }.inspect
    puts "#{label}: status=#{response.status} notify=#{msg} err=#{response.parsed_body["error_message"].to_s[0, 80].inspect}"
  rescue => e
    puts "#{label}: RAISED #{e.class}: #{e.message[0, 140]}"
  end

  it "probes" do
    base = { id: product.unique_permalink, name: "P" }
    probe("16b rich_content string description", base.merge(rich_content: [{ title: "T", description: "hello" }]))
    probe("23 integrations provider empty", base.merge(integrations: { discord: {} }))
    probe("23b integrations provider keyed details", base.merge(integrations: { discord: { keep_inactive_members: false, integration_details: { "0" => { server_id: "0" } } } }))
    probe("15 variants strings", base.merge(variants: ["x"]))
    probe("15b rich_content strings", base.merge(rich_content: ["x"]))
    probe("18 public_files status array", base.merge(public_files: [{ id: "x", name: "n", status: ["saved"] }]))
    probe("21 variants integrations array", base.merge(variants: [{ name: "A", price_difference_cents: 100, integrations: ["discord"] }]))
    probe("26 rich_content page description keyed root", base.merge(rich_content: [{ title: "T", description: { "0" => { type: "doc", content: [{ type: "p" }] } } }]))
    probe("27 rich_content page description content string", base.merge(rich_content: [{ title: "T", description: { type: "doc", content: "hello" } }]))
    probe("28 rich_content page description nil", base.merge(rich_content: [{ title: "T", description: nil }]))
    probe("29 integrations provider scalar", base.merge(integrations: { discord: "1" }))
    probe("30 integrations provider bool", base.merge(integrations: { discord: true }))
    probe("31 variant rich_content string", base.merge(variants: [{ name: "A", price_difference_cents: 100, rich_content: "x" }]))
    probe("32 variant rich_content page desc string", base.merge(variants: [{ name: "A", price_difference_cents: 100, rich_content: [{ title: "T", description: "hello" }] }]))
    probe("33 call product call_limitation_info array", base.merge(call_limitation_info: []))
  end
end
