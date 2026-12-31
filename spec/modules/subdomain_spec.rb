# frozen_string_literal: true

require "spec_helper"

describe Subdomain do
  before do
    @seller1 = create(:user)
    @seller1.username = "test_user" # old style username
    @seller1.save(validate: false)

    @seller2 = create(:user, username: "testuser2") # new style username

    @seller3 = create(:user, username: nil)

    @root_domain_without_port = URI("#{PROTOCOL}://#{ROOT_DOMAIN}").host
  end

  describe "#find_seller_by_request" do
    def request_obj(username)
      username = username.tr("_", "-") # convert underscores to hyphens in usernames
      OpenStruct.new({ host: "#{username}.#{@root_domain_without_port}", subdomains: [username] })
    end

    it "does not match sellers with blank usernames" do
      root_domain_request = OpenStruct.new({ host: @root_domain_without_port, subdomains: [] })
      expect(Subdomain.find_seller_by_request(root_domain_request)).to eq nil
    end

    it "finds the sellers using request subdomain" do
      expect(Subdomain.find_seller_by_request(request_obj(@seller1.username))).to eq @seller1
      expect(Subdomain.find_seller_by_request(request_obj(@seller2.username))).to eq @seller2
      expect(Subdomain.find_seller_by_request(request_obj(@seller3.external_id))).to eq @seller3
    end

    context "when seller is marked as deleted" do
      before do
        @seller1.mark_deleted!
      end

      it "does not find the seller" do
        expect(Subdomain.find_seller_by_request(request_obj(@seller1.username))).to be_nil
      end
    end
  end

  describe "#find_seller_by_hostname" do
    def subdomain_url(username)
      [username.tr("_", "-"), @root_domain_without_port].join(".")
    end

    it "does not match sellers with blank usernames" do
      expect(Subdomain.find_seller_by_hostname(@root_domain_without_port)).to eq nil
    end

    it "finds the sellers using request subdomain" do
      expect(Subdomain.find_seller_by_hostname(subdomain_url(@seller1.username))).to eq @seller1
      expect(Subdomain.find_seller_by_hostname(subdomain_url(@seller2.username))).to eq @seller2
    end

    context "when seller is marked as deleted" do
      before do
        @seller1.mark_deleted!
      end

      it "does not find the seller" do
        expect(Subdomain.find_seller_by_hostname(subdomain_url(@seller1.username))).to be_nil
      end
    end
  end

  describe "#subdomain_host?" do
    it "returns true for a seller subdomain" do
      expect(Subdomain.subdomain_host?("seller.#{@root_domain_without_port}")).to eq(true)
    end

    it "ignores case and a trailing dot" do
      expect(Subdomain.subdomain_host?("Seller.#{@root_domain_without_port.upcase}.")).to eq(true)
    end

    it "returns false for the root domain" do
      expect(Subdomain.subdomain_host?(@root_domain_without_port)).to eq(false)
    end

    it "returns false for a lookalike host that only looks like it ends with our domain" do
      expect(Subdomain.subdomain_host?("evil-#{@root_domain_without_port}")).to eq(false)
    end

    it "returns false when the subdomain has more than one label" do
      expect(Subdomain.subdomain_host?("a.b.#{@root_domain_without_port}")).to eq(false)
    end

    it "returns false for a non-string" do
      expect(Subdomain.subdomain_host?(true)).to eq(false)
      expect(Subdomain.subdomain_host?(nil)).to eq(false)
    end
  end

  describe "#subdomain_request?" do
    it "returns true when it's a valid subdomain request" do
      domain = "test.#{@root_domain_without_port}"

      expect(Subdomain.send(:subdomain_request?, domain).present?).to eq(true)
    end

    it "returns false when hostname contains underscore" do
      domain = "test_123.#{@root_domain_without_port}"

      expect(Subdomain.send(:subdomain_request?, domain).present?).to eq(false)
    end

    it "returns false when hostname doesn't look like a subdomain request" do
      domain = "sample.example.com"

      expect(Subdomain.send(:subdomain_request?, domain).present?).to eq(false)
    end
  end
end
