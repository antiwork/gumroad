# frozen_string_literal: true

FactoryBot.define do
  factory :call_availability_exception do
    association :call, factory: :call_product
    date { Date.current }
  end
end
