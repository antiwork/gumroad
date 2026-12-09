# frozen_string_literal: true

module ProductPagination
  include Pagy::Backend

  private
    def sort_and_paginate_products(collection:, user_id:, key: nil, direction: nil, page: 1, per_page:)
      direction = direction == "desc" ? "desc" : "asc"
      page = 1 if page.to_i <= 0
      if collection.elasticsearch_key?(key)
        collection.elasticsearch_sorted_and_paginated_by(key:, direction:, page:, per_page:, user_id:)
      else
        pagination, products = pagy(collection.sorted_by(key:, direction:, user_id:).order(created_at: :desc), limit: per_page, page:, overflow: :last_page)
        [PagyPresenter.new(pagination).props, products]
      end
    end
end
