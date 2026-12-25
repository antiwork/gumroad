# frozen_string_literal: true

require "spec_helper"

describe Onetime::BackfillUsernameRedirects, :versioning do
  let(:seller) { create(:user, username: "first") }
  let(:stripe_accounts) { [] }

  before do
    create(:product, user: seller)
    stub_stripe_pages
  end

  # Stripe's own list endpoint, one account per page.
  def stub_stripe_pages
    stub_request(:get, "https://api.stripe.com/v1/accounts").with(query: hash_including("limit" => "100")).to_return do |request|
      after = request.uri.query_values["starting_after"]
      index = after ? stripe_accounts.index { _1[:id] == after } + 1 : 0
      page = { object: "list", url: "/v1/accounts", data: stripe_accounts[index, 1].to_a, has_more: index + 1 < stripe_accounts.size }
      { status: 200, body: page.to_json, headers: { "Content-Type" => "application/json" } }
    end
  end

  def stripe_account_at(url, user: seller, **attributes)
    merchant_account = create(:merchant_account, user:, charge_processor_merchant_id: "acct_#{SecureRandom.hex(8)}", **attributes)
    stripe_accounts << { id: merchant_account.charge_processor_merchant_id, object: "account", business_profile: { url: } }
    merchant_account
  end

  def store_at(username, path = "")
    "#{PROTOCOL}://#{Subdomain.from_username(username)}#{path}"
  end

  # Leaves the change history as it is for a change made before the table existed.
  def rename(user, username)
    user.update!(username:)
    UsernameRedirect.delete_all
  end

  it "redirects every former username in the history, dated when the seller left it" do
    travel_to(3.days.ago) { rename(seller, "second") }
    travel_to(2.days.ago) { rename(seller, "third") }

    expect(described_class.process(dry_run: false)).to eq(redirected: 2)

    expect(UsernameRedirect.find_seller("first")).to eq(seller)
    expect(UsernameRedirect.find_seller("second")).to eq(seller)
    expect(UsernameRedirect.find_by(username: "first").updated_at).to be_within(1.minute).of(3.days.ago)
  end

  it "writes nothing in a dry run" do
    rename(seller, "second")

    expect { expect(described_class.process[:redirected]).to eq(1) }.not_to change(UsernameRedirect, :count)
  end

  it "changes nothing when run again" do
    stub_const("UsernameRedirect::MAX_PER_SELLER", 2)
    %w[second third fourth].each { rename(seller, _1) }
    described_class.process(dry_run: false)

    expect do
      expect(described_class.process(dry_run: false)).to eq(already_redirected: 2, over_limit: 1)
    end.not_to change { UsernameRedirect.pluck(:id, :username) }
    expect(UsernameRedirect.pluck(:username)).to contain_exactly("second", "third")
  end

  it "skips a name that is in use now" do
    rename(seller, "second")
    create(:user, username: "first")

    expect(described_class.process(dry_run: false)).to eq(in_use: 1)
    expect(UsernameRedirect.count).to eq(0)
  end

  it "gives a name to the last seller who used it" do
    last_seller = create(:user, username: "other")
    create(:product, user: last_seller)
    rename(seller, "second")
    rename(last_seller, "first")
    rename(last_seller, "third")

    described_class.process(dry_run: false, batch_size: 1)

    expect(UsernameRedirect.find_by(username: "first").seller).to eq(last_seller)
  end

  it "skips a closed account" do
    rename(seller, "second")
    seller.deactivate!

    expect(described_class.process(dry_run: false)).to eq(closed_account: 2)
    expect(UsernameRedirect.count).to eq(0)
  end

  it "skips a name whose last seller closed their account" do
    last_seller = create(:user, username: "other")
    rename(seller, "second")
    rename(last_seller, "first")
    last_seller.deactivate!

    described_class.process(dry_run: false)

    expect(UsernameRedirect.find_by(username: "first")).to be_nil
  end

  it "skips a reserved name" do
    seller.update_columns(username: "admin")
    rename(seller, "second")

    expect(described_class.process(dry_run: false)).to eq(reserved: 1)
  end

  it "skips an account without a product or a post" do
    seller.links.each(&:mark_deleted!)
    rename(seller, "second")

    expect(described_class.process(dry_run: false)).to eq(no_product_or_post: 1)
    expect(UsernameRedirect.count).to eq(0)
  end

  it "counts the names over the limit in a dry run" do
    stub_const("UsernameRedirect::MAX_PER_SELLER", 2)
    %w[second third fourth].each { rename(seller, _1) }

    expect(described_class.process).to eq(redirected: 2, over_limit: 1)
  end

  describe "names Stripe still holds" do
    it "redirects them, read from every page" do
      seller.update_columns(username: "current")
      other_seller = create(:user, username: "renamed")
      create(:audience_installment, seller: other_seller)
      stripe_account_at("https://example.com", user: create(:user))
      merchant_account = stripe_account_at(store_at("old_style", "/l/book"), created_at: 2.years.ago)
      stripe_account_at(store_at("before").delete_prefix("#{PROTOCOL}://").upcase, user: other_seller)

      expect(described_class.process(dry_run: false)).to eq(redirected: 2)

      expect(UsernameRedirect.find_seller("old-style")).to eq(seller)
      expect(UsernameRedirect.find_by(username: "old_style").updated_at).to be_within(1.second).of(merchant_account.created_at)
      expect(UsernameRedirect.find_seller("before")).to eq(other_seller)
    end

    it "reads Stripe and writes nothing in a dry run" do
      stripe_account_at(store_at("before"))

      expect { expect(described_class.process).to eq(redirected: 1) }.not_to change(UsernameRedirect, :count)

      expect(a_request(:get, "https://api.stripe.com/v1/accounts").with(query: { limit: "100" })).to have_been_made
      expect(a_request(:post, /api\.stripe\.com/)).not_to have_been_made
    end

    it "prefers the change history" do
      stub_const("UsernameRedirect::MAX_PER_SELLER", 1)
      rename(seller, "second")
      stripe_account_at(store_at("before"))

      expect(described_class.process(dry_run: false)).to eq(redirected: 1, over_limit: 1)
      expect(UsernameRedirect.pluck(:username)).to eq(["first"])
    end

    it "skips a name that is in use now" do
      create(:user, username: "taken")
      stripe_account_at(store_at("taken"))

      expect(described_class.process(dry_run: false)).to eq(in_use: 1)
    end

    it "skips an account without a product or a post" do
      stripe_account_at(store_at("before"), user: create(:user))

      expect(described_class.process(dry_run: false)).to eq(no_product_or_post: 1)
    end

    it "skips a closed account, a removed one and one Gumroad does not manage" do
      closed_seller = create(:user)
      create(:product, user: closed_seller)
      closed_seller.update_columns(deleted_at: Time.current)
      stripe_account_at(store_at("closed"), user: closed_seller)
      stripe_account_at(store_at("removed")).mark_deleted!
      stripe_account_at(store_at("connected"), json_data: { meta: { stripe_connect: "true" } })
      stripe_accounts << { id: "acct_unknown", object: "account", business_profile: { url: store_at("unknown") } }
      stripe_accounts << { id: "acct_rejected", object: "account" }

      expect(described_class.process(dry_run: false)).to be_empty
    end

    root_domain = URI("#{PROTOCOL}://#{ROOT_DOMAIN}").host
    [
      nil,
      "",
      "not a url",
      "https://example.com/before",
      "https://before.example.com",
      "https://before.#{root_domain}.example.com",
      "https://example.com/before.#{root_domain}",
      "https://#{root_domain}/before",
      "https://app.#{root_domain}/before",
      "https://www.#{root_domain}",
      "https://a.before.#{root_domain}",
      "https://1234567890123.#{root_domain}",
      "https://first.#{root_domain}",
    ].each do |url|
      it "skips #{url.inspect}, which is not a former store address" do
        stripe_account_at(url)

        expect(described_class.process(dry_run: false)).to be_empty
      end
    end
  end
end
