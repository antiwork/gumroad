# frozen_string_literal: true

module BasePrice::Shared
  def clean_price(price_string)
    clean = price_string.to_s.gsub(/[^-0-9.,]/, "") # allow commas for now
    # A comma before one or two digits is a decimal point in every currency, JPY and VND included:
    # they have no minor units, but "150,50" is the seller writing 150.50 (which rounds to 151).
    if clean.match?(/,\d{1,2}\z/) # euro style, incl. one-digit decimal
      clean = clean.delete(".") # remove euro 1000^x delimiters
      clean = clean.tr(",", ".") # replace euro comma with decimal
    end
    clean = clean.gsub(/[^-0-9.]/, "") # remove commas
    string_to_price_cents(price_currency_type.to_sym, clean)
  end

  def save_recurring_prices!(recurrence_price_values)
    enabled_recurrences = recurrence_price_values.select { |_, attributes| attributes[:enabled].to_s == "true" }

    enabled_recurrences.each do |recurrence, attributes|
      price = attributes[:price]
      # TODO: :product_edit_react cleanup
      if price.blank? && attributes[:price_cents].blank?
        errors.add(:base, "Please provide a price for all selected payment options.")
        raise Link::LinkInvalid
      end
      # TODO: :product_edit_react cleanup
      price_cents = attributes[:price_cents] || clean_price(price)

      suggested_price = attributes[:suggested_price]
      # TODO: :product_edit_react cleanup
      suggested_price_cents = attributes[:suggested_price_cents] || (suggested_price.present? ? clean_price(suggested_price) : nil)
      create_or_update_new_price!(
        price_cents:,
        suggested_price_cents:,
        recurrence:,
        is_rental: false
      )
    end

    recurrences_to_delete = (BasePrice::Recurrence.all - enabled_recurrences.keys.map(&:to_s)).push(nil)
    # A product has exactly one display currency, but create_or_update_new_price! scopes its
    # upsert by currency — so changing the currency writes a new row and leaves the old one
    # alive. Two live rows per recurrence make available_price_cents (and the search index it
    # feeds) report both denominations, and Variant#recurrence_price_values picks whichever
    # row is first by id, which is the stale one. Retire anything not in the current currency.
    prices_to_delete = prices.alive.where(recurrence: recurrences_to_delete)
                             .or(prices.alive.where.not(currency: price_currency_type))
    prices_to_delete.map(&:mark_deleted!)

    enqueue_index_update_for(["price_cents", "available_price_cents"]) if prices_to_delete.any?

    save!
  end

  # Bounds of a 32-bit signed integer column; outside them the write raises ActiveModel::RangeError.
  MIN_PRICE_CENTS = -2_147_483_648
  MAX_PRICE_CENTS = 2_147_483_647

  def price_must_be_within_range
    # A stored price written before the currency's current minimum (a legacy ₹1 product, say)
    # must not stop the product from being deleted: the delete save only stamps `deleted_at`, and
    # the seller cannot edit their way out of a floor that their row predates. A restore and every
    # other save still run this validation.
    return if being_marked_as_deleted?

    currency_config = CURRENCY_CHOICES[price_currency_type]
    unless currency_config
      errors.add(:base, "'#{price_currency_type}' is not a supported currency.")
      return
    end
    min_price = currency_config["min_price"]

    prices_to_validate.compact.each do |price_cents_to_validate|
      case price_range_violation(price_cents_to_validate)
      when :too_large
        errors.add(:base, "Sorry, the price entered is too large.")
      when :below_minimum
        errors.add(:base, "Sorry, a product must be at least #{MoneyFormatter.format(min_price, price_currency_type.to_sym, no_cents_if_whole: true, symbol: true)}.")
      when :above_unverified_maximum
        errors.add(:base, "Sorry, we don't support pricing products above $5,000.")
      end
    end
  end

  # Why price_must_be_within_range would reject this amount in the current currency, or nil.
  def price_range_violation(price_cents)
    return if price_cents == 0

    min_price = CURRENCY_CHOICES.dig(price_currency_type, "min_price")
    return if min_price.nil?

    if price_cents > MAX_PRICE_CENTS
      :too_large
    elsif price_cents < min_price
      :below_minimum
    elsif user.max_product_price && get_usd_cents(price_currency_type, price_cents) > user.max_product_price
      :above_unverified_maximum
    end
  end

  private
    # Private: This method checks to see if a price with the passed in recurrence, currency, and rental/buy status exists.
    # If so, it updates it with the additional properties. If not, it creates a new price.
    #
    # price_cents - The amount of the Price to be created
    # recurrence - The recurrence of the price to be created. It could be nil for non-recurring-billing products.
    # is_rental - Indicating if the newly created Price is for rentals.
    # suggested_price_cents - The suggested amount to pay if pay-what-you-want is enabled. Can be nil if PWYW is not enabled.
    #
    def create_or_update_new_price!(price_cents:, recurrence:, is_rental:, suggested_price_cents: nil)
      if is_rental && price_cents.nil?
        errors.add(:base, "Please enter the rental price.")
        raise ActiveRecord::RecordInvalid.new(self)
      end

      ActiveRecord::Base.transaction do
        scoped_prices = is_rental ? prices.alive.is_rental : prices.alive.is_buy
        scoped_prices = scoped_prices.where(currency: price_currency_type, recurrence:)

        price = scoped_prices.last || scoped_prices.new
        price.price_cents = price_cents
        price.suggested_price_cents = suggested_price_cents
        price.is_rental = is_rental
        changed = price.changed?
        begin
          price.save!
        rescue => e
          errors.add(:base, price.errors.full_messages.to_sentence)
          raise e
        end

        if changed
          alive_prices.reset
          enqueue_index_update_for(["price_cents", "available_price_cents"])
        end
      end
    end

    def prices_to_validate
      prices.alive.where(currency: price_currency_type).pluck(:price_cents)
    end
end
