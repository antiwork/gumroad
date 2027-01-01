# frozen_string_literal: true

module Product::BundlesMarketing
  YEAR_BUNDLE = "year"
  BEST_SELLING_BUNDLE = "best_selling"
  EVERYTHING_BUNDLE = "everything"

  # A constant would keep the year in which the process started.
  def self.bundle_name(type)
    case type
    when YEAR_BUNDLE then "#{1.year.ago.year} Bundle"
    when BEST_SELLING_BUNDLE then "Best Selling Bundle"
    when EVERYTHING_BUNDLE then "Everything Bundle"
    end
  end
end
