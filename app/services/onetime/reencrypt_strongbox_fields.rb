# frozen_string_literal: true

module Onetime
  # Rewrites values the strongbox gem stored as RSA ciphertext with Active Record Encryption.
  # Safe to rerun: only rows still holding RSA ciphertext are loaded. Returns the ids of rows it left
  # as they are: those that could not be decrypted, and those whose decrypted value does not look
  # like a tax ID or account number. `dry_run: true` returns the same ids without writing anything.
  class ReencryptStrongboxFields
    MODELS = [UserComplianceInfo, BankAccount, Guardian].freeze
    BATCH_SIZE = 1_000
    # Every Active Record Encryption payload is a JSON object that starts with its payload key.
    # Quoted as-is: through the attribute type, the pattern itself would be encrypted.
    ENCRYPTED_PREFIX = '{"p":'
    # PKCS#1 v1.5 padding accepts about 1 in 100,000 corrupt or wrong-key blocks, which then decrypt to
    # random bytes. Rewriting one would destroy its only ciphertext, so anything that is not short,
    # valid text is left alone and reported.
    MAX_PLAUSIBLE_BYTES = 64

    def self.process(...)
      new.process(...)
    end

    def process(batch_size: BATCH_SIZE, dry_run: false)
      MODELS.each_with_object(Hash.new { |skipped, model| skipped[model] = [] }) do |model, skipped|
        rows_with_rsa_ciphertext(model).in_batches(of: batch_size) do |batch|
          ReplicaLagWatcher.watch unless dry_run
          batch.each do |record|
            if dry_run
              skipped[model.name] << record.id unless plausible?(record)
            else
              record.with_lock { plausible?(record) ? record.encrypt : skipped[model.name] << record.id }
            end
          rescue ActiveRecord::Encryption::Errors::Decryption
            skipped[model.name] << record.id
          end
        end
      end
    end

    private
      # Includes soft-deleted rows: their ciphertext is just as exposed.
      def rows_with_rsa_ciphertext(model)
        table = model.arel_table
        model.unscoped.where(
          model.encrypted_attributes.map { |field| table[field].not_eq(nil).and(table[field].does_not_match(Arel::Nodes.build_quoted("#{ENCRYPTED_PREFIX}%"))) }.reduce(:or)
        )
      end

      # read_attribute, not the reader: CardBankAccount overrides #account_number.
      def plausible?(record)
        record.class.encrypted_attributes.all? do |name|
          value = record.read_attribute(name)
          next true if value.nil?

          text = value.dup.force_encoding(Encoding::UTF_8)
          next false unless value.bytesize <= MAX_PLAUSIBLE_BYTES && text.valid_encoding? && !text.match?(/[[:cntrl:]]/)

          name != :account_number || record.account_number_last_four.blank? || text.end_with?(record.account_number_last_four)
        end
      end
  end
end
