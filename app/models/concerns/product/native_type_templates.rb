# frozen_string_literal: true

module Product::NativeTypeTemplates
  extend ActiveSupport::Concern

  DEFAULT_ATTRIBUTES_FOR_TYPE = {
    podcast: [
      { name: "Episodes", value: "" },
      { name: "Total length", value: "" }
    ],
    ebook: [
      { name: "Pages", value: "" }
    ],
    audiobook: [
      { name: "Length", value: "" }
    ],
  }.freeze

  PRODUCT_TYPES_THAT_INCLUDE_LAST_POST = ["membership", "newsletter"].freeze

  # `skip_default_attributes` is for a caller that has already filled additional details itself:
  # the seeded rows would otherwise replace them, and an explicit empty list would come back as
  # the template's single blank row (see Api::V2::LinksController#create).
  def set_template_properties_if_needed(skip_default_attributes: false)
    return if self.native_type.blank?

    if !skip_default_attributes && DEFAULT_ATTRIBUTES_FOR_TYPE.key?(self.native_type.to_sym)
      save_custom_attributes(DEFAULT_ATTRIBUTES_FOR_TYPE[self.native_type.to_sym])
    end
    self.should_include_last_post = true if PRODUCT_TYPES_THAT_INCLUDE_LAST_POST.include?(native_type)
  end
end
