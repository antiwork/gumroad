# frozen_string_literal: true

# Gives each GET request a total time limit for Elasticsearch searches (see WebSearchLimits).
# Other methods are left alone: they can charge a card or save data, and must not stop halfway.
module LimitsSearchTime
  extend ActiveSupport::Concern

  included do
    before_action :limit_search_time, if: -> { request.get? || request.head? }

    rescue_from WebSearchLimits::BudgetExceeded, with: :render_search_unavailable
  end

  private
    def limit_search_time
      WebSearchLimits.start
    end

    def render_search_unavailable(error)
      Rails.logger.warn("[LimitsSearchTime] #{controller_name}##{action_name}: #{error.message}")
      return if performed?

      response.headers["Retry-After"] = "30"
      if request.format.json?
        render json: { success: false, message: "This is taking longer than usual. Please try again in a minute." }, status: :service_unavailable
      else
        render file: Rails.public_path.join("slow_search.html"), layout: false, content_type: "text/html", status: :service_unavailable
      end
    end
end
