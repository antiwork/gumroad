# frozen_string_literal: true

require "spec_helper"

describe "SaaS fee calculator", :js, type: :system do
  it "estimates direct card sales for a visitor, including the automatic discount after the threshold" do
    visit saas_path

    [[10, 1, "7.91"], [100, 200, "17,260"], [100, 201, "17,351.30"], [100, 400, "35,520"]].each do |price, sales, net|
      execute_script(<<~JS, price, sales)
        const price = document.querySelector('[data-saas-calc-input="price"]');
        const sales = document.querySelector('[data-saas-calc-input="sales"]');
        price.value = arguments[0];
        sales.value = arguments[1];
        sales.dispatchEvent(new Event("input"));
      JS

      expect(page).to have_css("[data-saas-calc-keep]", exact_text: net, count: 2)
    end
  end
end
