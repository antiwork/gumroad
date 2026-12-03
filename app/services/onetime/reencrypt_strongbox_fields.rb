# frozen_string_literal: true

module Onetime
  # Rewrites values the strongbox gem stored as RSA ciphertext with Active Record Encryption.
  # Safe to rerun: only rows still holding RSA ciphertext are loaded. Returns the ids of rows that
  # could not be decrypted, which are left as they are.
  class ReencryptStrongboxFields
    MODELS = [UserComplianceInfo, BankAccount, Guardian].freeze
    BATCH_SIZE = 1_000
    # Every Active Record Encryption payload is a JSON object that starts with its payload key.
    # Quoted as-is: through the attribute type, the pattern itself would be encrypted.
    ENCRYPTED_PREFIX = '{"p":'

    def self.process(...)
      new.process(...)
    end

    def process(batch_size: BATCH_SIZE)
      MODELS.each_with_object(Hash.new { |failed, model| failed[model] = [] }) do |model, failed|
        rows_with_rsa_ciphertext(model).in_batches(of: batch_size) do |batch|
          ReplicaLagWatcher.watch
          batch.each do |record|
            record.with_lock { record.encrypt }
          rescue ActiveRecord::Encryption::Errors::Decryption
            failed[model.name] << record.id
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
  end
end
