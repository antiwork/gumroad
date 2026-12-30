# frozen_string_literal: true

FactoryBot.define do
  factory :lulu_edition do
    base_variant { create(:variant, variant_category: create(:variant_category, link: create(:product)), is_printed_edition: true) }
    pod_package_id { "0600X0900.BW.STD.PB.060UW444.MXX" }
    revision { SecureRandom.uuid }

    trait :passed do
      interior_url { "#{S3_BASE_URL}attachments/seller/guid/original/pages.pdf" }
      interior_status { "passed" }
      interior_md5 { "md5" }
      interior_validation_id { "1" }
      page_count { 200 }
      cover_url { "#{S3_BASE_URL}attachments/seller/guid/original/cover.pdf" }
      cover_status { "passed" }
      cover_md5 { "md5" }
      cover_validation_id { "2" }
      cover_width_points { 919 }
      cover_height_points { 666 }
      cost_cents_by_country { { "US" => 855, "US_REMOTE" => 828, "CA" => 813, "GB" => 774 } }
      shipping_cents_by_destination { { "US" => [629, 767], "US_REMOTE" => [823, 983], "CA" => [1302, 1535], "GB" => [522, 641] } }
      check_started_at { Time.current }
    end
  end
end
