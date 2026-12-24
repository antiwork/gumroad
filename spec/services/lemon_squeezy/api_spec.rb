# frozen_string_literal: true

require "spec_helper"

describe LemonSqueezy::Api do
  let(:api) { described_class.new(" ls-key ") }
  let(:deadline) { Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5 }

  it "sends the key as a bearer token and follows the pages of a list" do
    [1, 2].each do |page|
      stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/products").with(headers: { "Authorization" => "Bearer ls-key", "Accept" => "application/vnd.api+json" }, query: { "page[number]" => page, "page[size]" => 100 })
        .to_return(lemon_squeezy_response(data: [{ id: page.to_s }], meta: { page: { lastPage: 2 } }))
    end

    expect(api.list("/products", deadline:).map { _1["id"] }).to eq(%w[1 2])
  end

  it "stops a list that passes its deadline" do
    expect { api.list("/products", deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1) }.to raise_error(described_class::TemporaryError)
  end

  it "rejects a blank key without a request" do
    expect { described_class.new(" ").get("/users/me") }.to raise_error(described_class::InvalidKey, "Enter your Lemon Squeezy API key.")
  end

  it "rejects a key with a line break without a request" do
    ["qa\r\nX-QA: 1", "qa\nAccept: text/html", "qa\rX-QA: 1"].each do |key|
      expect { described_class.new(key).get("/users/me") }.to raise_error(described_class::InvalidKey, "Lemon Squeezy did not accept this API key. Check that you copied all of it.")
    end
  end

  it "maps the response codes to errors" do
    { 401 => described_class::InvalidKey, 404 => described_class::NotFound, 429 => described_class::TemporaryError, 503 => described_class::TemporaryError, 400 => described_class::Error }.each do |status, error|
      stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/users/me").to_return(lemon_squeezy_response({}, status:))

      expect { api.get("/users/me") }.to raise_error(error)
    end
  end

  it "does not follow a redirect" do
    stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/users/me").to_return(status: 302, headers: { "Location" => "https://example.com/" })

    expect { api.get("/users/me") }.to raise_error(described_class::Error, "Lemon Squeezy answered with HTTP 302.")
  end

  describe "#file" do
    it "returns the current download link and the filename" do
      stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/files/12").to_return(lemon_squeezy_response(data: { id: "12", attributes: { name: "pack.zip", download_url: "https://files.example.com/signed" } }))

      expect(api.file(described_class.file_url(12))).to eq(url: "https://files.example.com/signed", filename: "pack.zip")
    end

    it "refuses an address that is not a Lemon Squeezy file" do
      expect { api.file("https://api.lemonsqueezy.com/v1/users/me") }.to raise_error(described_class::Error, "Not a Lemon Squeezy file.")
      expect { api.file("https://example.com/v1/files/12") }.to raise_error(described_class::Error, "Not a Lemon Squeezy file.")
    end
  end
end
