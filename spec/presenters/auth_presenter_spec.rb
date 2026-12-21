# frozen_string_literal: true

require "spec_helper"

describe AuthPresenter do
  let(:params) { {} }
  let(:application) { nil }
  let(:presenter) { described_class.new(params:, application:) }

  describe "#login_props" do
    context "with no params" do
      it "returns correct props" do
        expect(presenter.login_props).to eq(
          {
            email: nil,
            application_name: nil,
            application_icon_url: nil,
          }
        )
      end
    end

    context "with an oauth application" do
      let(:application) { create(:oauth_application, name: "Test App") }

      it "returns correct props" do
        expect(presenter.login_props).to eq(
          {
            email: nil,
            application_name: "Test App",
            application_icon_url: ActionController::Base.helpers.image_path("gumroad_app.png"),
          }
        )
      end

      it "returns the application's own icon when it has one" do
        allow(application).to receive(:icon_url).and_return("https://cdn.example.com/icon.png")

        expect(presenter.login_props[:application_icon_url]).to eq("https://cdn.example.com/icon.png")
      end

      context "when the application is a dynamically registered MCP client" do
        let(:application) { create(:oauth_application, name: "Test App", mcp_dynamic_client: true) }

        it "returns Gumroad's mark, as the consent screen does" do
          expect(presenter.login_props[:application_icon_url]).to eq(ActionController::Base.helpers.image_path("logo-g.svg"))
        end
      end
    end
  end

  describe "#signup_props" do
    context "with no options and data" do
      before do
        $redis.del(RedisKey.total_made)
        $redis.del(RedisKey.number_of_creators)
      end

      it "returns correct props" do
        expect(presenter.signup_props).to eq(
          {
            email: nil,
            application_name: nil,
            application_icon_url: nil,
            referrer: nil,
            stats: {
              number_of_creators: 0,
              total_made: 0,
            },
          }
        )
      end
    end

    context "with options passed" do
      let(:referrer) { create(:user, name: "Test Referrer") }
      let(:params) { { referrer: referrer.username } }
      let(:application) { create(:oauth_application, name: "Test App") }

      before do
        $redis.mset(
          RedisKey.total_made, 923_456_789,
          RedisKey.number_of_creators, 56_789
        )
      end

      it "returns correct props" do
        expect(presenter.signup_props).to eq(
          {
            email: nil,
            application_name: "Test App",
            application_icon_url: ActionController::Base.helpers.image_path("gumroad_app.png"),
            referrer: {
              id: referrer.external_id,
              name: referrer.name,
            },
            stats: {
              number_of_creators: 56_789,
              total_made: 923_456_789,
            },
          }
        )
      end
    end

    context "with a team invitation" do
      let(:team_invitation) { create(:team_invitation) }
      let(:params) do
        {
          next: Rails.application.routes.url_helpers.accept_settings_team_invitation_path(team_invitation.external_id, email: team_invitation.email)
        }
      end

      it "extracts the email to prefill" do
        expect(presenter.signup_props).to include(email: team_invitation.email)
      end
    end

    context "when the Redis read stalls" do
      before { described_class::LAST_SIGNUP_STATS.clear }

      it "serves the last values this process read instead of zeros" do
        $redis.mset(
          RedisKey.total_made, 923_456_789,
          RedisKey.number_of_creators, 56_789
        )
        expect(presenter.signup_props[:stats]).to eq(number_of_creators: 56_789, total_made: 923_456_789)

        allow($redis).to receive(:mget).and_raise(RedisClient::Error.new("Waited 1.0 seconds"))

        expect(presenter.signup_props[:stats]).to eq(number_of_creators: 56_789, total_made: 923_456_789)
      end

      it "renders zeros only when this process has never read the values" do
        allow($redis).to receive(:mget).and_raise(Redis::TimeoutError.new("Waited 1.0 seconds"))

        expect(presenter.signup_props[:stats]).to eq(number_of_creators: 0, total_made: 0)
      end
    end
  end
end
