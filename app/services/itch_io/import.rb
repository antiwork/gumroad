# frozen_string_literal: true

# Starts a seller's own import from itch.io: lists the projects with the seller's API key and stores the
# picked ones as a PartnerMigration, which the seller then confirms on the same page as a partner's import.
#
# A confirmed catalog never changes, so each new import is a new batch with the projects that no earlier
# batch imported. That lets a seller move a large account in steps, and run a failed project again.
class ItchIo::Import
  class Error < StandardError; end

  # The picker sends one parameter for each project, and Rack accepts 4,096 of them.
  MAX_PROJECTS = 4_000

  NO_PROJECTS_MESSAGE = "This itch.io account has no projects."
  NOTHING_TO_IMPORT_MESSAGE = "Every project on this account is already imported or cannot be imported."
  NOTHING_PICKED_MESSAGE = "Pick at least one project."
  ALREADY_IMPORTED_REASON = "Already imported."

  def initialize(api_key)
    @api_key = api_key.to_s.strip
  end

  # Every project of the account. The ones that Gumroad cannot take have an `unavailable_reason`.
  def projects(selected_ids: nil)
    taken_ids = PartnerMigration.reserved_product_ids(confirmed_batches)
    catalog.projects.each do |project|
      project.unavailable_reason = ALREADY_IMPORTED_REASON if taken_ids.include?(project.id)
      project.selected = project.unavailable_reason.nil? && (selected_ids.nil? || selected_ids.include?(project.id))
    end
  end

  # Stores the picked projects, or every available one, in place of the last list that the seller did not
  # confirm. Returns the migration of part 1 and the code that opens its pages.
  def store!(project_ids: nil)
    raise Error, NO_PROJECTS_MESSAGE if catalog.projects.empty?
    raise Error, "This account has more than #{MAX_PROJECTS.to_fs(:delimited)} projects. Contact Gumroad support to import it." if catalog.projects.size > MAX_PROJECTS

    application.with_lock do
      release_unfinished_products!
      products = projects(selected_ids: project_ids&.to_set).filter_map { _1.product if _1.selected }
      raise Error, project_ids ? NOTHING_PICKED_MESSAGE : NOTHING_TO_IMPORT_MESSAGE if products.empty?

      imports.where(status: PartnerMigration::STATUS_PENDING).delete_all
      PartnerMigration.create_self_serve!(oauth_application: application, external_user_id: catalog.external_user_id, products:, source_api_key: api_key, batch: imports.maximum(:batch).to_i + 1)
    end
  end

  private
    attr_reader :api_key

    def application = @application ||= PartnerMigration.itch_io_application

    def catalog = @catalog ||= ItchIo::Catalog.new(ItchIo::Api.new(api_key)).fetch

    def imports = PartnerMigration.where(oauth_application: application, external_user_id: catalog.external_user_id)

    def confirmed_batches = imports.where.not(status: PartnerMigration::STATUS_PENDING)

    # An import that ended early, for example after too many retries, has products with no result. They
    # count as taken until they have an error, and nothing runs that import again.
    def release_unfinished_products!
      imports.where(status: PartnerMigration::STATUS_FAILED).find_each(batch_size: 10) do |part|
        results = part.results.to_h
        missing = part.products.each_index.map(&:to_s) - results.keys
        next if missing.empty?

        part.update!(results: results.merge(missing.index_with { { "error" => part.failure_reason.presence || "The import stopped before this product." } }))
      end
    end
end
