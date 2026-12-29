# frozen_string_literal: true

require "spec_helper"

describe Lulu::Api do
  let(:token_url) { "#{described_class::BASE_URL}#{described_class::TOKEN_PATH}" }
  let(:calculation_url) { "#{described_class::BASE_URL}/print-job-cost-calculations/" }
  let(:arguments) do
    {
      line_items: [{ pod_package_id: "0600X0900.BW.STD.PB.060UW444.MXX", page_count: 200, quantity: 1 }],
      shipping_address: { city: "London", country_code: "GB" },
      shipping_option: "MAIL",
    }
  end
  let(:api) { described_class.new }

  def json(body, status: 200)
    { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }
  end

  before { stub_request(:post, token_url).to_return(json({ access_token: "lulu-token", expires_in: 3600 })) }

  it "gets one token with the client credentials and uses it for each calculation" do
    calculation = stub_request(:post, calculation_url)
      .with(headers: { "Authorization" => "Bearer lulu-token", "Content-Type" => "application/json", "User-Agent" => "Gumroad" }, body: arguments.to_json)
      .to_return(json({ currency: "USD" }, status: 201))

    2.times { expect(api.cost_calculation(**arguments)).to eq("currency" => "USD") }

    expect(calculation).to have_been_requested.twice
    expect(a_request(:post, token_url).with(
      basic_auth: [GlobalConfig.get("LULU_CLIENT_KEY"), GlobalConfig.get("LULU_CLIENT_SECRET")],
      headers: { "User-Agent" => "Gumroad" },
      body: { grant_type: "client_credentials" }
    )).to have_been_made.once
  end

  it "raises without a request when a credential is not set" do
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("LULU_CLIENT_SECRET").and_return(nil)

    expect { api.cost_calculation(**arguments) }.to raise_error(described_class::InvalidCredentials, "The Lulu credentials are not set.")
    expect(a_request(:any, /lulu\.com/)).not_to have_been_made
  end

  it "raises when Lulu does not accept the credentials" do
    stub_request(:post, token_url).to_return(json({ error: "invalid_client" }, status: 401))

    expect { api.cost_calculation(**arguments) }.to raise_error(described_class::InvalidCredentials, "Lulu did not accept our credentials.")
    expect(a_request(:post, calculation_url)).not_to have_been_made
  end

  it "raises when the token response has no token" do
    stub_request(:post, token_url).to_return(json({}))

    expect { api.cost_calculation(**arguments) }.to raise_error(described_class::Error, "Lulu sent no access token.")
  end

  it "maps the response codes to errors" do
    {
      400 => described_class::InvalidRequest,
      401 => described_class::InvalidCredentials,
      403 => described_class::Error,
      404 => described_class::Error,
      429 => described_class::TemporaryError,
      500 => described_class::TemporaryError,
      503 => described_class::TemporaryError,
    }.each do |status, error|
      stub_request(:post, calculation_url).to_return(json({}, status:))

      expect { api.cost_calculation(**arguments) }.to raise_error { expect(_1).to be_instance_of(error) }
    end
  end

  it "passes on Lulu's reason for a refusal, without its whole length" do
    stub_request(:post, calculation_url).to_return(json({ line_items: ["page_count must be in range 32-800", "x" * 5_000] }, status: 400))

    expect { api.cost_calculation(**arguments) }.to raise_error(described_class::InvalidRequest) { |error|
      expect(error.message).to include("page_count must be in range 32-800")
      expect(error.message.length).to be < 600
    }
  end

  it "does not follow a redirect" do
    stub_request(:post, calculation_url).to_return(status: 302, headers: { "Location" => "https://example.com/" })

    expect { api.cost_calculation(**arguments) }.to raise_error(described_class::Error, "Lulu answered with HTTP 302.")
    expect(a_request(:any, "https://example.com/")).not_to have_been_made
  end

  it "raises a temporary error when the connection fails" do
    [Net::ReadTimeout, Errno::ECONNRESET, Errno::ETIMEDOUT, IOError].each do |failure|
      stub_request(:post, calculation_url).to_raise(failure)

      expect { api.cost_calculation(**arguments) }.to raise_error(described_class::TemporaryError, "Lulu did not answer (#{failure}).")
    end
  end

  it "raises when the response is not a JSON object" do
    ["<html></html>", "[]", ""].each do |body|
      stub_request(:post, calculation_url).to_return(status: 201, body:, headers: { "Content-Type" => "application/json" })

      expect { api.cost_calculation(**arguments) }.to raise_error(described_class::Error, "Lulu sent a response that we could not read.")
    end
  end
end
