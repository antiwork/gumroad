# frozen_string_literal: true

require "spec_helper"

describe "Retired marketing pages", type: :request do
  before { host! DOMAIN }

  %w[/gumclaw /careers /careers/engineer /jobs].each do |path|
    it "redirects #{path} to the about page" do
      get path

      expect(response).to redirect_to("http://#{DOMAIN}/about")
    end
  end
end
