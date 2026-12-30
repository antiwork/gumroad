# frozen_string_literal: true

# Gives the target every index of the source, with the same mapping, aliases and settings.
class SearchMigration::Indices
  SETTINGS = %w[analysis mapping number_of_replicas number_of_shards search sort].freeze
  # Shards of 10 to 50 GB, as AWS advises, and a replica for every index.
  PRODUCTION_SETTINGS = {
    "purchases" => { "number_of_shards" => 28 },
    "audience_members" => { "number_of_shards" => 3, "number_of_replicas" => 1 },
    "product_page_views" => { "number_of_shards" => 1 },
    "checkout_page_views" => { "number_of_replicas" => 1 },
  }.freeze
  # Production makes the page view index of a new month from this template.
  TEMPLATE = "product_page_views_template"

  class << self
    # Returns the uuids of each index on the source and the target, by index name.
    def sync(from)
      source, target = SearchMigration.clients(from)
      wanted = definitions(source)
      existing = definitions(target)
      wanted.each do |name, definition|
        if !existing.key?(name)
          create(target, name, definition)
        elsif existing[name]["mappings"] != definition["mappings"]
          target.indices.put_mapping(index: name, body: definition["mappings"])
        end
      end
      copy_template(source, target)

      created = definitions(target)
      wanted.to_h { |name, definition| [name, [definition, created.fetch(name)].map { _1.dig("settings", "index", "uuid") }] }
    end

    private
      def definitions(cluster)
        cluster.indices.get(index: SearchMigration.index_names, ignore_unavailable: true)
      end

      def create(target, name, definition)
        settings = definition.dig("settings", "index").slice(*SETTINGS)
        settings.merge!(PRODUCTION_SETTINGS.fetch(definition["aliases"].keys.first, {})) if Rails.env.production?
        target.indices.create(index: name, body: definition.slice("aliases", "mappings").merge("settings" => settings))
      end

      def copy_template(source, target)
        return if template_on(target)
        return unless template = template_on(source)

        settings = PRODUCTION_SETTINGS.fetch("product_page_views")
        target.indices.put_index_template(name: TEMPLATE, body: template.deep_merge("template" => { "settings" => { "index" => settings } }))
      end

      def template_on(cluster)
        cluster.indices.get_index_template(name: TEMPLATE, ignore: 404)["index_templates"]&.first&.fetch("index_template")
      end
  end
end
