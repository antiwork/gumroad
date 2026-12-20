# frozen_string_literal: true

# Rejects a product-editor save that was built from a stale snapshot before it
# can overwrite newer data. The editor submits the FULL product on every save,
# so a session working from outdated data (an old tab, a slow load, a second
# editor session) resubmits existing page/variant ids carrying old content.
# Those writes are plain in-place updates: nothing is deleted, so the deletion
# guards (Product::RichContentDeletionGuard, shipped for gumroad-private#1230)
# never fire, and the newer content is silently reverted with no confirmation
# and no notification. This guard is the optimistic-concurrency counterpart
# for that overwrite case (gumroad-private#1295).
#
# How it works: the editor is served each page's and variant's `updated_at`
# when it loads (and refreshed values after every successful save), and echoes
# them back with the save payload. For a membership tier the served value also
# covers its prices, which live in a separate table and don't bump the tier
# row itself (see snapshot_at). Inside the save's transaction, after the
# product row is locked and before anything is mutated, this guard compares
# each echoed timestamp against the stored row. Running under that lock is
# what makes the check binding rather than advisory: concurrent saves of the
# same product are serialized on the row, so the second one re-reads what the
# first wrote instead of both reading the same pre-write state and both being
# allowed through. A stored row
# that changed AFTER the snapshot was served means another session (or another
# tab) saved in between — the save is rejected with a structured conflict so
# the editor can tell the seller to reload, and a Sentry notification is sent
# alongside the rejection (diagnostics, not a substitute for it).
#
# The check is deliberately fail-open when a timestamp is missing or
# unparseable: payloads from editor sessions predating this feature (open tabs
# at deploy time) and any client that doesn't echo timestamps keep saving the
# way they always did. Only a client that claims a snapshot time is held to it.
#
# ⚠️ THE SELLER-BLOCKING REJECTION IS CURRENTLY OFF (gumroad-private#1295).
#
# When this shipped, blocking was on for everyone, and production showed the
# check is not yet safe to enforce: in its first ~12 hours it blocked 363 real
# saves for 61 sellers, and every sampled block was a false positive — the
# payload submitted exactly as many pages and variants as the product had, so
# nothing was being overwritten at all. The reason is that the timestamp the
# editor echoes is not a reliable description of what the session has seen:
#
#   * Page timestamps were already part of the editor's payload BEFORE this
#     guard existed (RichContents#rich_content_json has served `updated_at`
#     for a long time), so the "fail open for tabs open at deploy time"
#     allowance above never actually applied to pages. A tab from before the
#     deploy carries a real page id and a page timestamp it has no way to
#     refresh, and gets blocked.
#   * Any editor path that re-renders without adopting the timestamp handed
#     back by the previous save leaves the session holding an older value
#     than the row, which then reads as a conflict on the very next save.
#
# So the seller-visible 409 is gated behind the `product_editor_stale_content_block`
# Flipper flag, which is OFF by default. Everything else is unchanged: the
# staleness detection still runs, and it still reports to Sentry (under a
# distinct observe-only message) so the follow-up work on the payload contract
# keeps its diagnostics. Re-enabling is a flag flip once the editor reliably
# reports a snapshot the server can trust — but the intended replacement is a
# server-issued whole-editor revision token rather than these per-row
# timestamps (see gumroad-private#1329).
#
# The deletion guards from #6178/#6244 (Product::RichContentDeletionGuard,
# Product::VariantCategoryUpdaterService.ensure_deletion_intent!) are NOT
# affected by this flag and stay fully active — they are the protection that
# actually stopped the July 13/18/21 content wipes.
class Product::StaleContentWriteGuard
  MESSAGE = "This product was updated after this page was loaded, so saving now would overwrite those newer changes. Please reload the page to get the latest content, then make your edits again."

  # Kill switch for the seller-visible rejection. OFF (no Flipper gates) means
  # detect-and-report only: a stale payload is allowed through exactly as it was
  # before this guard shipped. Flip on per-seller
  # (`Feature.activate_user(:product_editor_stale_content_block, user)`) or by
  # percentage of actors to canary the enforcement once the payload contract is
  # trustworthy; `Feature.deactivate(:product_editor_stale_content_block)`
  # turns it back off without a deploy.
  BLOCK_FEATURE_NAME = :product_editor_stale_content_block

  # Sent when staleness is detected but NOT enforced. Deliberately a different
  # message from the blocking one so the two are separate Sentry issues: the
  # blocking issue must stay at zero events while the flag is off, and this one
  # carries the observe-only signal for the payload-contract work.
  OBSERVED_MESSAGE = "Observed stale product-editor save snapshot (not blocked; enforcement gated)"
  BLOCKED_MESSAGE = "Blocked product save built from a stale snapshot (would overwrite newer content)"

  # Raised before any mutation when the payload echoes snapshot timestamps
  # older than the stored rows. Carries the conflicting records so the
  # controller can return them and the editor can show the seller exactly
  # what changed underneath the session.
  class StaleContentConflict < Link::LinkInvalid
    attr_reader :stale_records

    def initialize(message, stale_records:)
      @stale_records = stale_records
      super(message)
    end
  end

  # pages_params: every page in the save payload (product-level and
  # variant-level), each a hash with :id and the echoed :updated_at.
  # variants_params: the payload's variants, each with :id and the echoed
  # :updated_at.
  # diagnostics: the same non-PII pre-save counts/flags the deletion guards
  # attach to their notifications (LinksController#deletion_guard_diagnostics).
  def self.ensure_fresh!(product:, pages_params:, variants_params:, diagnostics: {})
    stale_records = stale_pages(product, pages_params) + stale_variants(product, variants_params)
    return if stale_records.empty?

    blocking = enforcement_enabled?(product)

    # The notification accompanies the rejection so incidents are visible and
    # diagnosable from the alert alone — it never replaces the rejection. With
    # enforcement gated off we still send it (under OBSERVED_MESSAGE) so the
    # payload-contract follow-up keeps the same diagnostics without any
    # seller-visible effect.
    #
    # NOTE on volume: while enforcement is off, a session that never adopts its
    # refreshed timestamps succeeds and keeps its stale snapshot, so it can
    # notify once per save rather than once per seller-visible block. That is
    # accepted deliberately for now — the observe-only signal is the input to
    # the payload-contract work (gumroad-private#1360 / #1361) and under-reporting
    # it would hide the bug we are trying to characterise. If the volume becomes
    # a problem the lever is a Sentry-side sample rate on OBSERVED_MESSAGE, not
    # dropping events here. Tracked on gumroad-private#1295.
    ErrorNotifier.notify(
      blocking ? BLOCKED_MESSAGE : OBSERVED_MESSAGE,
      product_id: product.id,
      stale_page_external_ids: stale_records.select { _1[:type] == "page" }.map { _1[:id] },
      stale_variant_external_ids: stale_records.select { _1[:type] == "variant" }.map { _1[:id] },
      **diagnostics
    )
    # Enforcement off: the save proceeds exactly as it did before this guard
    # shipped. The deletion guards later in the save are untouched and still
    # block payloads that would remove content.
    return unless blocking

    product.errors.add(:base, MESSAGE)
    raise StaleContentConflict.new(MESSAGE, stale_records:)
  end

  KEPT_MESSAGE = "Kept newer page content over an unedited page from a stale product-editor snapshot"

  # Stops a stale session from writing back pages it never edited
  # (gumroad-private#6331).
  #
  # The editor submits every page on every save. A tab that loaded (or last
  # saved) a page at T0 still holds that copy when another tab saves newer text
  # at T1; when the old tab saves again, it writes its T0 copy over the T1 text,
  # though the seller never touched that page in the old tab. On 2026-12-14 one
  # such save put two course pages back to copies from two days earlier.
  #
  # The test is about content, not timestamps alone, so it cannot misfire the
  # way the timestamp-only block did (#6245 -> #6311): a page is kept only when
  #   * its echoed snapshot time is older than the stored row (stale?), and
  #   * the submitted title/description/layout differ from what is stored, and
  #   * they are exactly what the page held at the echoed snapshot time
  #     (PaperTrail), i.e. the session sends back what it was given.
  # A page the seller edited in the stale tab differs from its snapshot and is
  # written as before; that is a real conflict and stays with ensure_fresh!.
  # Every lookup that can't prove "unedited" (no version, a reify error, a
  # page with an upsell rewritten on save) leaves the page to the normal write.
  #
  # Kept pages get the stored values put into the payload in place, so every
  # later step of the save (file reconciliation, upsells, deletion guards)
  # sees the newer content, and nothing is ever blocked. Returns the external
  # ids of the kept pages; the controller leaves them out of the refreshed
  # timestamps, so the stale tab keeps echoing its old time and its next save
  # is checked the same way instead of reverting the page then.
  def self.keep_newer_unedited_pages!(product:, pages_params:, diagnostics: {})
    stored_pages_by_external_id = alive_pages_by_external_id(product)

    kept_ids = Array.wrap(pages_params).filter_map do |page|
      next unless page.is_a?(ActionController::Parameters) || page.is_a?(Hash)

      stored = page[:id].present? ? stored_pages_by_external_id[page[:id]] : nil
      next unless stale?(stored, page[:updated_at])
      next unless unedited_since_snapshot?(stored, page)

      page[:title] = stored.title
      page[:description] = ActionController::Parameters.new("type" => "doc", "content" => stored.description || []).permit!
      page[:layout] = stored.layout if page.key?(:layout)
      stored.external_id
    end

    ErrorNotifier.notify(KEPT_MESSAGE, product_id: product.id, kept_page_external_ids: kept_ids, **diagnostics) if kept_ids.any?
    kept_ids
  end

  def self.alive_pages_by_external_id(product)
    (product.alive_rich_contents.to_a +
      product.current_base_variants.flat_map { _1.alive_rich_contents.to_a }).index_by(&:external_id)
  end
  private_class_method :alive_pages_by_external_id

  def self.unedited_since_snapshot?(stored, page)
    submitted = page_state(title: page[:title], description: page.dig(:description, :content), layout: page[:layout], with_layout: page.key?(:layout))
    return false if submitted == page_state(title: stored.title, description: stored.description, layout: stored.layout, with_layout: page.key?(:layout))

    # The editor's timestamps are whole seconds (json_time_precision), so the
    # session's copy is the page as it stood at the end of that second.
    echoed = Time.zone.parse(page[:updated_at].to_s)
    snapshot = stored.paper_trail.version_at(echoed.change(usec: 999_999))
    return false if snapshot.nil?

    submitted == page_state(title: snapshot.title, description: snapshot.description, layout: snapshot.try(:layout), with_layout: page.key?(:layout))
  rescue StandardError => e
    Rails.logger.warn("StaleContentWriteGuard: snapshot lookup failed for page #{stored&.external_id} (#{e.class}: #{e.message}); writing the page as submitted")
    false
  end
  private_class_method :unedited_since_snapshot?

  # Same blank rules as the page write in LinksController#update
  # (`title.presence`, `description.presence || []`), compared as plain JSON.
  def self.page_state(title:, description:, layout:, with_layout:)
    state = { title: title.presence, description: JSON.parse((description.presence || []).to_json) }
    state[:layout] = layout.presence if with_layout
    state
  end
  private_class_method :page_state

  # Whether the seller-visible rejection is switched on for this product's
  # owner.
  #
  # Reading a Flipper flag is a Redis round trip, and this runs inside the
  # save's transaction while it holds the `SELECT ... FOR UPDATE` lock on the
  # product row. So a feature-store outage must not turn a save this guard was
  # about to ALLOW into a 500 — that would recreate, for a different reason, the
  # exact failure this gate exists to stop. A failed lookup therefore reads as
  # "not enforcing": the same fail-open direction as a missing or unparseable
  # timestamp, and the only direction consistent with why the flag exists.
  #
  # The actor is the product's OWNER rather than whoever is doing the editing,
  # so a canary cohort is a stable set of sellers and a collaborator editing
  # someone else's product gets the same behaviour that seller does.
  def self.enforcement_enabled?(product)
    Feature.active?(BLOCK_FEATURE_NAME, product.user)
  rescue StandardError => e
    # Deliberately swallowed: the alternative is failing a seller's save because
    # a feature-flag lookup blipped.
    Rails.logger.warn("StaleContentWriteGuard: #{BLOCK_FEATURE_NAME} lookup failed (#{e.class}: #{e.message}); not enforcing")
    false
  end
  private_class_method :enforcement_enabled?

  def self.stale_pages(product, pages_params)
    stored_pages_by_external_id = alive_pages_by_external_id(product)

    Array.wrap(pages_params).filter_map do |page|
      stored = page[:id].present? ? stored_pages_by_external_id[page[:id]] : nil
      next unless stale?(stored, page[:updated_at])

      { type: "page", id: stored.external_id, name: stored.title }
    end
  end
  private_class_method :stale_pages

  def self.stale_variants(product, variants_params)
    stored_variants_by_external_id = product.current_base_variants.index_by(&:external_id)

    Array.wrap(variants_params).filter_map do |variant|
      stored = variant[:id].present? ? stored_variants_by_external_id[variant[:id]] : nil
      next unless stale?(stored, variant[:updated_at], changed_at: stored && snapshot_at(stored))
      next unless overwrites_variant_attributes?(stored, variant) || overwrites_variant_prices?(stored, variant)

      { type: "variant", id: stored.external_id, name: stored.name }
    end
  end
  private_class_method :stale_variants

  # When a variant last changed in a way the editor can overwrite. A membership
  # tier's prices are rows in a separate table (VariantPrice), and saving them
  # does NOT bump the tier row's own updated_at — so the tier row's timestamp
  # alone would let a stale save revert a price another session had just
  # changed. Take the newest of the variant row and its price rows so a
  # price-only change is visible to the freshness check.
  #
  # ALL price rows count, not just the alive ones. Turning a recurrence off
  # soft-deletes its price row rather than writing a live one, so an alive-only
  # maximum wouldn't move at all — and a stale payload resubmitting that
  # recurrence would bring the deleted price straight back, which is exactly the
  # revert this guard exists to stop.
  #
  # This is also the value served to the editor as the variant's snapshot
  # timestamp (ProductPresenter) and refreshed after every save
  # (LinksController#content_updated_at_response). Those three have to agree:
  # if the editor were served the bare variant timestamp while the check
  # compared against the newer price timestamp, a seller whose tier prices were
  # last touched after the tier row itself would be told their own price edit
  # conflicts.
  def self.snapshot_at(variant)
    price_timestamp = variant.respond_to?(:prices) ? variant.prices.maximum(:updated_at) : nil
    [variant.updated_at, price_timestamp].compact.max
  end

  # Variant attributes the editor lets a seller change that live on the variant
  # row itself, so a stale save would revert them. Membership prices live in a
  # separate table and are compared separately (overwrites_variant_prices?).
  COMPARED_VARIANT_ATTRIBUTES = %i[name description price_difference_cents max_purchase_count duration_in_minutes closed_to_new_purchases].freeze

  # Whether a stale variant snapshot would actually change anything the seller
  # edits. A newer updated_at on a variant row does NOT by itself mean another
  # editor session saved: every sale of a limited-quantity variant touches the
  # row to bust the product cache (Purchase#touch_variants_if_limited_quantity,
  # via the after_transition on successful purchases). Rejecting on the
  # timestamp alone would block a seller from saving simply because their
  # product sold after they opened the editor — the exact opposite of the
  # protection this guard exists to give them.
  #
  # So a variant only counts as a conflict when the payload's values differ
  # from what's stored: that's when writing them would revert someone else's
  # change. When they're identical the write is a no-op for this variant and
  # there is nothing to protect. Attributes the payload doesn't mention are
  # skipped (the save won't touch them). Compared as strings because the
  # payload arrives as JSON/form values while the stored values are typed.
  def self.overwrites_variant_attributes?(stored, submitted)
    COMPARED_VARIANT_ATTRIBUTES.any? do |attribute|
      next false unless submitted.key?(attribute) || submitted.key?(attribute.to_s)

      submitted_value = submitted[attribute].nil? ? submitted[attribute.to_s] : submitted[attribute]
      next overwrites_close_setting?(stored, submitted_value) if attribute == :closed_to_new_purchases

      submitted_value.to_s != stored.public_send(attribute).to_s
    end
  end
  private_class_method :overwrites_variant_attributes?

  # Same rules as VariantCategoryUpdaterService#closed_to_new_purchases_param, which ignores the
  # value while the seller can't close tiers or when it casts to nil. A null cap is a real write.
  def self.overwrites_close_setting?(stored, submitted_value)
    return false unless stored.can_close_to_new_buyers?

    closed = ActiveModel::Type::Boolean.new.cast(submitted_value)
    !closed.nil? && closed != stored.closed_to_new_purchases?
  end
  private_class_method :overwrites_close_setting?

  # Whether the payload's membership prices for this tier differ from what's
  # stored — the same "would this write revert someone else's change?" question
  # as overwrites_variant_attributes?, asked of the tier's prices.
  #
  # Membership tier prices are VariantPrice rows, not columns on the variant, so
  # a full editor save that carries stale recurrence_price_values reverts them
  # without touching any attribute compared above. The editor submits cents
  # (`price_cents` / `suggested_price_cents`); the older form fields (`price` /
  # `suggested_price`, formatted strings) are only compared when no cents value
  # was submitted, so formatting differences can't manufacture a conflict.
  def self.overwrites_variant_prices?(stored, submitted)
    submitted_prices = fetch_value(submitted, :recurrence_price_values)
    return false if submitted_prices.blank?
    return false unless stored.respond_to?(:recurrence_price_values)

    stored_prices = stored.recurrence_price_values(for_edit: true)
    # ActionController::Parameters isn't Enumerable, so iterate its pairs
    # explicitly rather than relying on Enumerable#any?.
    submitted_prices.each_pair.any? do |recurrence, attributes|
      stored_attributes = stored_prices[recurrence.to_s] || {}
      submitted_enabled = fetch_value(attributes, :enabled).to_s == "true"
      # A recurrence being switched on or off is itself a change.
      next true if submitted_enabled != (stored_attributes[:enabled] == true)
      # Prices of a disabled recurrence aren't written, so nothing to protect.
      next false unless submitted_enabled

      price_differs?(attributes, stored_attributes, :price_cents, :price) ||
        price_differs?(attributes, stored_attributes, :suggested_price_cents, :suggested_price)
    end
  end
  private_class_method :overwrites_variant_prices?

  def self.price_differs?(submitted_attributes, stored_attributes, cents_key, formatted_key)
    submitted_cents = fetch_value(submitted_attributes, cents_key)
    return submitted_cents.to_s != stored_attributes[cents_key].to_s if submitted_cents.present?

    submitted_formatted = fetch_value(submitted_attributes, formatted_key)
    return false if submitted_formatted.blank?

    submitted_formatted.to_s != stored_attributes[formatted_key].to_s
  end
  private_class_method :price_differs?

  # Reads a value from a payload hash that may use symbol or string keys
  # (ActionController::Parameters and plain hashes both reach this guard).
  def self.fetch_value(attributes, key)
    return nil if attributes.nil?

    attributes[key].nil? ? attributes[key.to_s] : attributes[key]
  end
  private_class_method :fetch_value

  # Stale = the stored record changed after the snapshot the client echoed.
  # `changed_at` defaults to the row's own updated_at; callers pass a different
  # value where a record's editable state also lives in other rows (a
  # membership tier's prices — see snapshot_at).
  # Compared at whole-second precision because that's what the row's JSON
  # serialization served to the editor (this app's JSON time_precision is 0;
  # the column stores microseconds). Two writes inside the same second can't
  # be told apart — acceptable, since the incident class this guards against
  # involves minutes-to-days-old snapshots. Unknown ids are new records, not
  # overwrites; missing or unparseable echoes fail open (see the class
  # comment).
  def self.stale?(stored, echoed_updated_at, changed_at: nil)
    return false if stored.nil? || echoed_updated_at.blank?

    echoed = begin
      Time.zone.parse(echoed_updated_at.to_s)
    rescue ArgumentError
      nil
    end
    return false if echoed.nil?

    (changed_at || stored.updated_at).to_i > echoed.to_i
  end
  private_class_method :stale?
end
