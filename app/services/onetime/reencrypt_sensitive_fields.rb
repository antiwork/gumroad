# frozen_string_literal: true

module Onetime
  # Rewrites Strongbox's RSA ciphertext as AES-256-GCM (SensitiveFieldEncryption). Safe to rerun:
  # rewritten rows are skipped, and a row changed mid-run is left for the next run.
  class ReencryptSensitiveFields
    MODELS = [UserComplianceInfo, BankAccount, Guardian].freeze
    BATCH_SIZE = 1_000

    def self.process(...)
      new.process(...)
    end

    def process(batch_size: BATCH_SIZE)
      raise "#{SensitiveFieldEncryption::KEY_NAME} is not set" if SensitiveFieldEncryption::Lock.encryptor.nil?

      passphrase = GlobalConfig.get("STRONGBOX_GENERAL_PASSWORD")
      MODELS.each_with_object(Hash.new(0)) do |model, rewritten|
        model.lock_options.each_key do |field|
          legacy_rows(model, field).in_batches(of: batch_size) do |batch|
            ReplicaLagWatcher.watch
            batch.each do |record|
              legacy_ciphertext = record[field]
              lock = record.lock_for(field)
              lock.encrypt(lock.decrypt(passphrase))
              rewritten[model.name] += model.unscoped.where(id: record.id, field => legacy_ciphertext).update_all(field => record[field])
            end
          end
        end
      end
    end

    private
      # Soft-deleted rows too: their ciphertext is just as exposed. Selecting without `type` loads
      # BankAccount rows as the base class, so a retired STI type cannot stop the run.
      def legacy_rows(model, field)
        model.unscoped
             .select(:id, field)
             .where.not(field => [nil, ""])
             .where.not(model.arel_table[field].matches("#{SensitiveFieldEncryption::Lock::PREFIX}%"))
      end
  end
end
