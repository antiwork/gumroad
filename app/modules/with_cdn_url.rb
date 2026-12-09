# frozen_string_literal: true

module WithCdnUrl
  include CdnUrlHelper

  extend ActiveSupport::Concern

  class_methods do
    def has_cdn_url(*attributes)
      attributes.each do |attribute|
        define_method attribute do
          # Reading all attributes materializes unrelated serialized columns, which can
          # mark legacy JSON dirty solely because its stored formatting differs.
          replace_s3_urls_with_cdn_urls(self[attribute])
        end
      end
    end
  end
end
