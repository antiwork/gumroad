# frozen_string_literal: true

class Pages::ArticleStructuredData
  def self.build(page:, seller:, url:, profile_url:, image_url:)
    data = {
      "@context" => "https://schema.org",
      "@type" => "Article",
      "headline" => page.seo_title.presence || page.title,
      "description" => page.seo_description.presence,
      "url" => url,
      "image" => image_url.presence,
      "datePublished" => page.created_at.iso8601,
      "dateModified" => page.updated_at.iso8601,
    }.compact

    data["author"] = { "@type" => "Person", "name" => seller.name, "url" => profile_url } if seller.name.present?
    data
  end
end
