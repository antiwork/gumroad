# frozen_string_literal: true

# Stubs the Lemon Squeezy API as one account. Each item is { id:, **attributes }.
module LemonSqueezyApiHelpers
  def stub_lemon_squeezy_account(api_key: "ls-key", user_id: "77", stores: [{ id: 1, currency: "USD" }], products: [], variants: [], files: [])
    headers = { "Authorization" => "Bearer #{api_key}" }
    stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/users/me").with(headers:).to_return(lemon_squeezy_response(data: { id: user_id, attributes: {} }))
    { stores:, products:, variants:, files: }.each do |path, items|
      stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/#{path}").with(headers:, query: hash_including({})).to_return(lemon_squeezy_response(data: items.map { lemon_squeezy_item(_1) }, meta: { page: { lastPage: 1 } }))
    end
  end

  def lemon_squeezy_item(item) = { id: item[:id].to_s, attributes: item.except(:id) }

  def lemon_squeezy_response(body = nil, status: 200, **keys) = { status:, body: (body || keys).to_json, headers: { "Content-Type" => "application/vnd.api+json" } }
end

RSpec.configure { _1.include LemonSqueezyApiHelpers }
