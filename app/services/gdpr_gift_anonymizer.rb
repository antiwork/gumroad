# frozen_string_literal: true

# Clears one person's data from the gifts they gave or received. Part of it is on the other person's
# purchase: the recipient's purchase is a copy of the giver's checkout, and the giver's purchase holds
# the address a gift is mailed to. Shared by both erasure services.
class GdprGiftAnonymizer
  ADDRESS_COLUMNS = %i[full_name street_address city state zip_code country].freeze
  # The ZIP code, state and country stay on the giver's purchase: the sales tax reports read them.
  RECIPIENT_COLUMNS = %i[full_name street_address city].freeze

  # purchase_ids are the erased person's own purchases, and purchase_pii is what the erasure writes on them.
  def initialize(email:, anonymized_email:, purchase_ids:, purchase_pii:)
    # Gifts are also found by the anonymized address, so a later run finds the same ones again.
    @emails = [email, anonymized_email].compact_blank.uniq
    @anonymized_email = anonymized_email
    @purchase_ids = purchase_ids
    # No name rather than "[deleted]": receipts show the name on a recipient's purchase as the giver's.
    @checkout_pii = purchase_pii.except(:email).merge(full_name: nil)
  end

  # Returns the number of rows rewritten.
  def anonymize!
    @counts = Hash.new(0)
    Gift.transaction do
      given = gifts(:gifter)
      received = gifts(:giftee)
      clear_checkout_copies!(other_purchase_ids(given, :giftee_purchase_id))
      clear_delivery_addresses!(other_purchase_ids(received, :gifter_purchase_id))
      @counts[:gifts_as_gifter] = given.update_all(gifter_email: @anonymized_email, gift_note: nil)
      @counts[:gifts_as_giftee] = received.update_all(giftee_email: @anonymized_email, gift_note: nil)
    end
    @counts
  end

  private
    # Two queries, so that each one uses its index.
    def gifts(side)
      ids = Gift.where("#{side}_purchase_id": @purchase_ids).ids | Gift.where("#{side}_email": @emails).ids
      Gift.where(id: ids)
    end

    def other_purchase_ids(gifts, column)
      gifts.pluck(column).compact - @purchase_ids
    end

    def clear_checkout_copies!(purchase_ids)
      # On a mailed gift the name and address are the recipient's own.
      mailed_ids = with_address(purchase_ids)
      update_purchases!(mailed_ids, @checkout_pii.except(*ADDRESS_COLUMNS))
      update_purchases!(purchase_ids - mailed_ids, @checkout_pii)
      # The recipient types the answers that are asked for after the purchase.
      PurchaseCustomField.where(purchase_id: purchase_ids).not_is_post_purchase.update_all(value: GdprDataErasureService::ANONYMIZED_VALUE)
    end

    def clear_delivery_addresses!(purchase_ids)
      update_purchases!(with_address(purchase_ids), RECIPIENT_COLUMNS.index_with(nil))
    end

    def with_address(purchase_ids)
      Purchase.where(id: purchase_ids).where.not(street_address: [nil, ""]).ids
    end

    def update_purchases!(purchase_ids, attributes)
      @counts[:gift_purchases] += Purchase.where(id: purchase_ids).update_all(attributes)
      @counts[:versions] += GdprVersionRedactor.redact!(item_type: "Purchase", item_ids: purchase_ids, attributes: attributes.keys)
      # update_all runs no callbacks, so the search index would keep the old values.
      fields = ElasticsearchIndexerWorker.columns_to_fields(attributes.keys.map(&:to_s), mapping: Purchase::ATTRIBUTE_TO_SEARCH_FIELDS)
      AfterCommitEverywhere.after_commit do
        purchase_ids.each do |purchase_id|
          ElasticsearchIndexerWorker.perform_async("update", { "record_id" => purchase_id, "class_name" => "Purchase", "fields" => fields })
        end
      end
    end
end
