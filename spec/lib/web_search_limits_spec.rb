# frozen_string_literal: true

require "spec_helper"

describe WebSearchLimits do
  # A client wired like EsClient, with a fake server that records what each try was given.
  let(:tries) { [] }
  let(:server) { ->(_env) { ok } }
  def ok(body = {}) = [200, { "content-type" => "application/json" }, body.to_json]
  # A client asks for the server's version before its first request.
  let(:version_check) { -> { ok(version: { number: "3.9.0", distribution: "opensearch" }) } }
  let(:client) do
    recorder = tries
    respond = ->(env) { server.call(env) }
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      [:get, :post].each do |verb|
        stub.public_send(verb, /.*/) do |env|
          next version_check.call if env.url.path == "/"

          recorder << env.request.timeout
          respond.call(env)
        end
      end
    end
    OpenSearch::Client.new(host: "http://search.test:9200", retry_on_failure: 5, transport_options: { request: { timeout: 15 } }) do |faraday|
      faraday.use WebSearchLimits::Middleware
      faraday.adapter :test, stubs
    end.tap { _1.transport.transport.extend(WebSearchLimits::Transport) }
  end
  let(:clock) { [0.0] }

  before do
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock.first }
  end

  after { described_class.stop }

  def take(seconds)
    clock[0] += seconds
  end

  def search
    client.search(index: "products", body: { query: { match_all: {} } })
  end

  it "is wired into the application's client" do
    transport = EsClient.transport.transport
    expect(transport.singleton_class.include?(WebSearchLimits::Transport)).to eq(true)
    expect(transport.connections.first.connection.builder.handlers).to include(WebSearchLimits::Middleware)
  end

  it "gives up on a server that accepts the connection and never answers" do
    allow(Process).to receive(:clock_gettime).and_call_original
    stub_const("#{described_class}::SEARCH_TIMEOUT_SECONDS", 0.2)
    stub_const("#{described_class}::MINIMUM_TIMEOUT_SECONDS", 0.1)
    silent_server = TCPServer.new("127.0.0.1", 0)
    real_client = OpenSearch::Client.new(host: "http://127.0.0.1:#{silent_server.addr[1]}", retry_on_failure: 5, transport_options: { request: { timeout: 15 } }) do |faraday|
      faraday.use WebSearchLimits::Middleware
    end
    real_client.transport.transport.extend(WebSearchLimits::Transport)
    described_class.start

    started_at = Time.now
    expect { real_client.search(index: "products", body: {}) }.to raise_error(described_class::BudgetExceeded)
    expect(Time.now - started_at).to be < 3
  ensure
    silent_server&.close
  end

  context "without a limit" do
    let(:server) { ->(env) { take(env.request.timeout) && raise(Faraday::TimeoutError) } }

    it "keeps the client's own timeout and retries" do
      expect { search }.to raise_error(Faraday::TimeoutError) { expect(_1).not_to be_a(described_class::BudgetExceeded) }

      expect(tries).to eq([15] * 6)
    end
  end

  context "with a limit" do
    before { described_class.start }

    context "when the cluster does not answer" do
      let(:server) { ->(env) { take(env.request.timeout) && raise(Faraday::TimeoutError) } }

      it "tries twice within the budget, then refuses more searches without calling the cluster" do
        expect { search }.to raise_error(described_class::BudgetExceeded)
        expect(tries).to eq([5, 5])

        expect { search }.to raise_error(described_class::BudgetExceeded)
        expect(tries.size).to eq(2)
      end

      it "limits the client's check of the server's version" do
        version_checks = 0
        allow(version_check).to receive(:call) { (version_checks += 1) && raise(Faraday::TimeoutError) }

        expect { search }.to raise_error(described_class::BudgetExceeded)
        expect(version_checks).to eq(2)
        expect(tries).to be_empty
      end

      it "limits counts" do
        expect { client.count(index: "products") }.to raise_error(described_class::BudgetExceeded)

        expect(tries).to eq([5, 5])
      end

      it "does not limit writes" do
        expect { client.update_by_query(index: "products", body: {}) }.to raise_error(Faraday::TimeoutError)

        expect(tries).to eq([15] * 6)
      end

      it "does not limit work inside without_limits, and limits what comes after it" do
        expect { described_class.without_limits { search } }.to raise_error(Faraday::TimeoutError)
        expect(tries).to eq([15] * 6)

        expect(Current.web_search_seconds_left).to eq(described_class::BUDGET_SECONDS)
      end
    end

    context "when each search is slow but answers" do
      let(:server) { ->(_env) { take(4) && ok } }

      it "adds them up, giving each only what is left" do
        3.times { search }

        expect(tries).to eq([5, 5, 2])
        expect { search }.to raise_error(described_class::BudgetExceeded)
      end
    end

    context "when searches are quick" do
      let(:server) { ->(_env) { take(0.2) && ok } }

      it "allows any number of them" do
        150.times { search }

        expect(tries).to eq([5] * 150)
      end
    end
  end
end
