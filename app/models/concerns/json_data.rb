# frozen_string_literal: true

# Mixin for modules that contain a `json_data` field. Adds functions that
# standardize how data is stored within the `json_data` field, and what happens
# if the data within is not present or blank.
#
# All functions are safe to call when `json_data` is nil and it does not need
# to be initialized before use.
module JsonData
  extend ActiveSupport::Concern

  included do
    # `comparable: true` compares the deserialized hash instead of the encoded text.
    # Rows written by an older encoder can hold escape sequences the current encoder never
    # emits (`\u0026` for `&`), so re-encoding a read value produces different bytes and AR
    # treats a plain read as an in-place change: the record goes dirty on an accessor read, and
    # `lock!`/`with_lock` then raise "Locking a record with unpersisted changes is not
    # supported" (Sentry GUMROAD-2H3, seller media upload -> CreatePublicMediaService#save_within_quota).
    serialize :json_data, coder: JSON, comparable: true

    before_save :merge_json_data_with_current_row, if: -> { persisted? && json_data_changed? }
    after_save :ensure_json_data_fits_column, if: :saved_change_to_json_data?
  end

  class_methods do
    # Public: Defines both reader and writer methods for an attributes
    # stored within json_data.
    # Can be used with a single attribute at a time.
    #  * attribute – the name of the attribute, as a symbol
    #  * default – the value that will be returned by the reader if the value is blank
    #              the default may be a lambda, Proc, or a static value.
    def attr_json_data_accessor(attribute, default: nil)
      attr_json_data_reader(attribute, default:)
      attr_json_data_writer(attribute)
    end

    # Public: Defines reader methods for attributes in json_data.
    # Can be used with a single attribute at a time.
    #  * attribute – the name of the attribute, as a symbol
    #  * default – the value that will be returned if the value is blank
    #              the default may be a lambda, Proc, or a static value.
    def attr_json_data_reader(attribute, default: nil)
      define_method(attribute) do
        default_value = default.try(:respond_to?, :call) ? instance_exec(&default) : default
        json_data_for_attr(attribute.to_s, default: default_value)
      end
    end

    # Public: Defines writer methods for attributes in json_data.
    # Can be used with a single attribute at a time.
    #  * attribute – the name of the attribute, as a symbol
    def attr_json_data_writer(attribute)
      define_method("#{attribute}=") do |value|
        set_json_data_for_attr(attribute.to_s, value)
      end
    end
  end

  # Public: Returns the json_data field, instantiating it to an empty hash if
  # it is not already set.
  def json_data
    if self[:json_data].nil?
      # A nil the caller assigned over stored data is a change of its own (`json_data = nil` then
      # save clears the column), so only a fill that started from a clean attribute is forgotten.
      already_changed = json_data_changed?
      self[:json_data] = {}
      if persisted? && !already_changed
        # Instantiating the hash on a saved row must not leave the record dirty: the assignment
        # above marks `json_data` changed, and `with_lock`/`lock!` then refuse the record with
        # "Locking a record with unpersisted changes is not supported". An ordinary read of a
        # json_data-backed accessor on a seller whose column is NULL broke the next lock-based
        # write path three times in one week (always-on workflow generator, chargeback-rate
        # pause release, payments settings save). Reading a value is not a change.
        # Forgetting the change also replaces the attribute with a fresh row value, so the
        # attribute read below is a different object than the one just assigned: the caller must
        # get THAT one, or a write into the returned hash is lost and never tracked.
        clear_attribute_change(:json_data)
      end
    end
    value = self[:json_data]
    raise ArgumentError, "json_data must be a hash" unless value.is_a?(Hash)

    value.deep_stringify_keys!
  end

  # Public: Sets the attribute on the json_data of this object, such that
  # calling with attribute 'attr' and value 'value' will result in a json_data
  # field containing:
  # { 'attr' => 'value' }
  def set_json_data_for_attr(attribute, value)
    json_data[attribute] = value
  end

  # Public: Gets the value for an attribute on the json_data of this object, such that
  # calling with attribute 'attr' of the following json_data would return 'value':
  # { 'attr' => 'value' }
  #
  # If the attr is not present in the json_data, the value passed as the default will be returned.
  def json_data_for_attr(attribute, default: nil)
    return json_data[attribute] if json_data && json_data[attribute].present?

    default
  end

  private
    # `json_data` is one text column holding many independent attributes, so a save writes the
    # whole blob from whatever this instance loaded. An instance that has been in memory across
    # another request's write therefore reverts that write — silently, since nothing about the
    # column is stale from ActiveRecord's point of view.
    #
    # Rebase our own delta (loaded value vs in-memory value) onto the row as it stands now, so a
    # save only moves the keys this instance actually touched. The FOR UPDATE read holds the row
    # until the enclosing save commits; without it the merge is just a narrower version of the
    # same race.
    def merge_json_data_with_current_row
      # Non-Hash was/current can appear when a row was written corruptly (e.g. a JSON string
      # scalar). deep_stringify_keys is Hash-only; treat corrupt shapes as {} so an intentional
      # rewrite (MerchantAccount disconnect clearing meta) is not aborted mid-save.
      was = json_data_was
      base = (was.is_a?(Hash) ? was : {}).deep_stringify_keys
      mine = json_data

      current = self.class.unscoped.lock.where(id:).pick(:json_data)
      return if current.nil?

      merged = (current.is_a?(Hash) ? current : {}).deep_stringify_keys
      (base.keys | mine.keys).each do |key|
        next if base.key?(key) == mine.key?(key) && base[key] == mine[key]

        mine.key?(key) ? merged[key] = mine[key] : merged.delete(key)
      end

      self[:json_data] = merged
    end

    # The connections run non-strict, so MySQL cuts an over-length value to a varchar's limit and
    # leaves JSON that no later read can parse. This runs after save, inside its transaction, so it
    # sees the value every before_* callback left, and raising rolls the write back.
    def ensure_json_data_fits_column
      column = column_for_attribute(:json_data)
      return unless column.type == :string

      written = read_attribute_before_type_cast("json_data").to_s.length
      return if written <= column.limit

      # The cached limit can predate a widening migration, so only a row that really holds less raises.
      stored = self.class.unscoped.where(id:).pick(Arel.sql("CHAR_LENGTH(json_data)"))
      raise ActiveRecord::ValueTooLong, "json_data is #{written} characters, over the #{column.limit}-character column" if stored != written
    end
end
