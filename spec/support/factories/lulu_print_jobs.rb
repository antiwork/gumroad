# frozen_string_literal: true

FactoryBot.define do
  factory :lulu_print_job do
    transient { edition { create(:lulu_edition, :passed) } }

    base_variant { edition.base_variant }
    purchase do
      create(:purchase, link: base_variant.owning_product, is_printed_edition_purchase: true, full_name: "Ada Reader", street_address: "1 Main St",
                        city: "Austin", state: "TX", zip_code: "78701", country: "United States")
    end
    quantity { 1 }
    shipping_level { "MAIL" }
    quoted_cost_cents { 14_84 }
    pod_package_id { edition.pod_package_id }
    interior_url { edition.interior_url }
    interior_md5 { edition.interior_md5 }
    cover_url { edition.cover_url }
    cover_md5 { edition.cover_md5 }

    trait :sent do
      sequence(:lulu_id) { _1.to_s }
      status { "unpaid" }
      submitted_at { Time.current }
    end
  end
end
