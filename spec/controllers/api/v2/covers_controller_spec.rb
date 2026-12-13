# frozen_string_literal: true

require "spec_helper"

describe Api::V2::CoversController do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let!(:cover) { create(:asset_preview, link: product) }
  let(:app) { create(:oauth_application, owner: create(:user)) }
  let(:token) { create("doorkeeper/access_token", application: app, resource_owner_id: seller.id, scopes: "edit_products") }

  describe "DELETE destroy" do
    it "deletes the cover after locking the product row, in the order the product save takes them" do
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
      begin
        delete :destroy, params: { link_id: product.external_id, id: cover.guid, access_token: token.token, format: :json }
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(response.parsed_body["success"]).to eq(true)
      expect(cover.reload).to be_deleted
      product_lock = statements.index { _1.match?(/FROM `links`.*FOR UPDATE/m) }
      preview_write = statements.index { _1.start_with?("UPDATE `asset_previews`") }
      expect(product_lock).to be_present
      expect(preview_write).to be_present
      expect(product_lock).to be < preview_write
    end

    it "answers that the cover was not found when it is not on the product" do
      delete :destroy, params: { link_id: product.external_id, id: SecureRandom.hex(16), access_token: token.token, format: :json }

      expect(response.parsed_body).to include("success" => false, "message" => "The cover was not found.")
      expect(cover.reload).not_to be_deleted
    end
  end
end
