# frozen_string_literal: true

# Rewrites the embeds Iframely made, wherever sellers' rich text is stored, so that they keep
# working once Iframely is gone: each becomes the provider's player, or Gumroad's frame for its
# page. Rendering rewrites them on the fly from the page's address alone; this also follows a page
# the way the editor does, to the player it names.
#
#   Onetime::RewriteLegacyMediaEmbeds.process                  # counts, writes nothing
#   Onetime::RewriteLegacyMediaEmbeds.process(dry_run: false)
module Onetime
  class RewriteLegacyMediaEmbeds
    BATCH_SIZE = 1_000
    # Deleted rows too, in case one is restored.
    SOURCES = {
      Link => :description,
      Installment => :message,
      RichContent => :description,
      SellerProfileRichTextSection => :json_data,
    }.freeze
    # Rich text nodes that keep an embed's HTML in their html attribute.
    EMBED_NODES = %w[raw mediaEmbed].freeze
    GUMROAD_FRAME = "Gumroad frame"
    NO_URL = "no URL"

    def self.process(dry_run: true, batch_size: BATCH_SIZE)
      new(dry_run:).process(batch_size:)
    end

    def initialize(dry_run:)
      @dry_run = dry_run
      @embeds_by_url = {}
    end

    def process(batch_size: BATCH_SIZE)
      records = Hash.new(0)
      embeds = Hash.new(0)

      SOURCES.each do |model, column|
        model.in_batches(of: batch_size) do |batch|
          ReplicaLagWatcher.watch
          candidates(batch, column).each do |record|
            value = rewrite(record[column]) do |page, embed|
              embeds[page ? [embed&.provider&.name || GUMROAD_FRAME, page.host] : [NO_URL]] += 1
            end
            next if value == record[column]

            records[model.name] += 1
            puts "[#{self.class.name}] #{model.name}=#{record.id} #{@dry_run ? "would rewrite" : "rewriting"}"
            write!(record, column) unless @dry_run
          end
        end
      end

      embeds.sort_by { |_key, count| -count }.each { |key, count| puts "[#{self.class.name}] #{key.join(" ")}: #{count}" }
      puts "[#{self.class.name}] done dry_run=#{@dry_run} records=#{records.to_h}"
      { records: records.to_h, embeds: embeds.to_h }
    end

    private
      def candidates(batch, column)
        column = batch.connection.quote_column_name(column)
        markers = MediaEmbeds::LegacyEmbeds::MARKERS
        batch.where(markers.map { "#{column} LIKE ?" }.join(" OR "), *markers.map { "%#{_1}%" })
      end

      # The scan can read a replica, so the row is read again under its lock before it is written.
      def write!(record, column)
        ApplicationRecord.connected_to(role: :writing) do
          record.with_lock do
            value = rewrite(record[column])
            record.update_column(column, value) unless value == record[column]
          end
        end
      end

      # HTML is rewritten as a whole; rich text, embed by embed, each with its node's page to fall back on.
      def rewrite(value, &block)
        return MediaEmbeds::LegacyEmbeds.rewrite(value, embed_for: method(:embed_for), &block) if value.is_a?(String)

        rewrite_nodes(value, &block)
      end

      def rewrite_nodes(value, &block)
        return value.map { rewrite_nodes(_1, &block) } if value.is_a?(Array)
        return value unless value.is_a?(Hash)

        attrs = value["attrs"]
        if EMBED_NODES.include?(value["type"]) && attrs.is_a?(Hash) && attrs["html"].is_a?(String)
          html = MediaEmbeds::LegacyEmbeds.rewrite(attrs["html"], url: attrs["url"], embed_for: method(:embed_for), &block)
          attrs = attrs.merge("html" => html)
        end
        value.to_h { |key, child| [key, key == "attrs" ? attrs : rewrite_nodes(child, &block)] }
      end

      def embed_for(page)
        @embeds_by_url.fetch(page.to_s) do
          @embeds_by_url[page.to_s] = MediaEmbeds::Providers.for_page(page) || MediaEmbeds::Resolver.new(page.to_s).embed
        end
      end
  end
end
