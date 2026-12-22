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
    msg = sent.map { |a| a.map { |x| x.is_a?(Exception) ? "#{x.class}: #{x.message.to_s[0, 90]} @ #{x.backtrace.grep(/gp2gs\/app/).first(2).map { |l| l.sub(%r{.*/gp2gs/}, "") }.join(" | ")}" : x.to_s[0, 50] } }.inspect
    puts "#{label}: status=#{response.status} notify=#{msg} err=#{response.parsed_body["error_message"].to_s[0, 70].inspect}"
  rescue => e
    puts "#{label}: RAISED #{e.class}: #{e.message[0, 140]}"
  end

  it "probes" do
    probe("files single object", { files: { url: "https://example.com/a.txt", name: "a" } })
    probe("files single object json", { files: { url: "https://example.com/a.txt", name: "a" } }, as_json: false)
    probe("files array of string", { files: ["x"] })
    probe("taxonomy keyed", { taxonomy_attribute_values: { "0" => { "name" => "x", "value" => "y" } } })
    probe("taxonomy flat", { taxonomy_attribute_values: { "x" => "y" } })
    probe("page description array", { rich_content: [{ title: "T", description: [] }] })
    probe("page description array inside", { rich_content: [{ title: "T", description: { type: "doc", content: [] } }] })
    probe("variant recurrence nested array", { variants: [{ name: "A", price_difference_cents: 100, recurrence_price_values: { monthly: [{ enabled: true }] } }] })
    probe("variant recurrence keyed", { variants: [{ name: "A", price_difference_cents: 100, recurrence_price_values: { "0" => { monthly: { enabled: true } } } }] })
    probe("variant recurrence flat bad", { variants: [{ name: "A", price_difference_cents: 100, recurrence_price_values: "x" }] })
    probe("variant rich_content array string", { variants: [{ name: "A", price_difference_cents: 100, rich_content: ["x"] }] })
    probe("variant rich_content page desc array", { variants: [{ name: "A", price_difference_cents: 100, rich_content: [{ title: "T", description: [] }] }] })
    probe("rich_content page title params", { rich_content: [{ title: { "a" => "b" }, description: { type: "doc", content: [{ type: "paragraph" }] } }] })
    probe("variant name params", { variants: [{ name: { "a" => "b" }, price_difference_cents: 100 }] })
    probe("integrations discord details array", { integrations: { discord: { keep_inactive_members: false, integration_details: ["server_id"] } } })
    probe("integrations discord details string", { integrations: { discord: { keep_inactive_members: false, integration_details: "x" } } })
    probe("integrations discord scalar keep bool", { integrations: { discord: { keep_inactive_members: { "a" => "b" } } } })
    probe("custom_attributes entries with Params name", { custom_attributes: [{ name: { "a" => "b" }, value: "v" }] })
    probe("file_attributes entry value params", { file_attributes: [{ name: "Length", value: { "a" => "b" } }] })
    probe("tags array of hash", { tags: [{ "0" => "x" }] })
    probe("covers array of hash", { covers: [{ "0" => "x" }] })
    probe("shipping_destinations keyed json", { shipping_destinations: { "0" => { country_code: "US" } } })
    probe("availabilities keyed json", { availabilities: { "0" => { start_time: "2026-12-23T10:00", end_time: "2026-12-23T11:00" } } })
  end
end
