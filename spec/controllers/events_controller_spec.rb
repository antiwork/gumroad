# frozen_string_literal: true

require "spec_helper"

describe EventsController, type: :controller do
  describe "POST #create" do
    it "does not record a purchase event from a client-supplied event name" do
      expect { post :create, params: { event_name: "purchase" } }
        .not_to change(Event, :count)
      expect(response).to be_successful
      expect(response.parsed_body).to eq({ "success" => true })
    end

    it "still records a permitted event name" do
      expect { post :create, params: { event_name: "first_purchase_on_profile_visit" } }
        .to change(Event, :count).by(1)
      expect(response).to be_successful
    end
  end
end
