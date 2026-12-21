# frozen_string_literal: true

require "spec_helper"

describe "Weekly Call availability editor", type: :system, js: true do
  let(:seller) { create(:user, :eligible_for_service_products) }
  let(:product) { create(:call_product, user: seller) }

  before do
    Feature.activate_user(:product_edit_react, seller)
    login_as seller
  end

  it "saves weekly hours" do
    visit edit_link_path(product.unique_permalink)

    within "[aria-label='Weekly hours']" do
      click_on "Add weekly hours"
      select "Sunday", from: "Weekday 1"
      find_field("Weekly from 1").fill_in with: "1000AM"
      find_field("Weekly to 1").fill_in with: "1500PM"
    end
    click_on "Save changes"
    expect(page).to have_alert(text: "Changes saved!")

    expect(product.call_availability_rules.reload.pluck(:day_of_week, :start_time, :end_time)).to eq([[0, "10:00", "15:00"]])
  end
end
