# frozen_string_literal: true

# Try MySQL 8.0 ALGORITHM=INSTANT before handing a schema change to
# pt-online-schema-change.
#
# Alterity routes every ALTER through pt-osc (config/initializers/alterity.rb),
# which is the right default for anything that has to rebuild the table. But a
# plain ADD COLUMN on MySQL 8.0 is a metadata-only change: it touches no rows and
# finishes in milliseconds regardless of table size. Sending it through pt-osc
# instead means copying the whole table.
#
# That is not just slow, it is the failure mode. On product_reviews (~6.9M rows,
# ~1GB) the copy ran past the deployer's ~31min migration wait, a following merge
# replaced the Nomad migration job mid-copy, and the killed run left its three
# triggers and `_product_reviews_new` behind. PtOscLeftoverCheck then correctly
# refused every subsequent migration and production deploys were blocked for
# hours with 24 merged commits undeployed (antiwork/gumroad-private#1810). The
# ALTER that caused it was:
#
#   ADD COLUMN seller_notified_at datetime(6)
#
# measured at 2.6ms with ALGORITHM=INSTANT. There was no row copy to interrupt,
# so there was nothing for the interruption to leave behind.
#
# WHY TRYING IS SAFE. MySQL validates ALGORITHM=INSTANT during ALTER preparation
# and refuses the whole statement atomically before modifying anything:
#
#   ADD INDEX          -> ERROR 1845 ALGORITHM=INSTANT is not supported for this operation
#   MODIFY column type -> ERROR 1846 ... Need to rebuild the table to change column type
#
# So there is no half-applied state to reason about: either the change is already
# done, or nothing happened and pt-osc runs exactly as it does today. The same
# applies when a table exhausts its instant-column budget (InnoDB allows a bounded
# number of instant additions before a rebuild is required) -- that surfaces as the
# same refusal and takes the same fallback path.
#
# The attempt runs with a short lock_wait_timeout, matching pt-osc's
# `--set-vars lock_wait_timeout=1`, so a busy table cannot make the probe itself
# the thing that hangs a deploy. Losing that race (ERROR 1205) says nothing about
# whether the change could be instant: it says something else held the table's
# metadata lock at that moment. Without a retry, one lost race is the same failure
# mode as above in a different shape: the ALTER goes to pt-osc, the copy runs for
# tens of minutes and then fails on its swap, while the same statement retried
# seconds later goes INSTANT. So the probe is retried for under half a minute
# before it falls through. Errors that are real answers about instant-ness (1845,
# 1846, 4092) still fall through on the first one.
#
# This does not replace the leftover guard or make pt-osc unnecessary. It removes
# the class of migration that never needed pt-osc in the first place from the set
# that can strand leftovers.
Rails.application.config.after_initialize do
  next unless defined?(Alterity)

  Alterity.singleton_class.prepend(Module.new do
    private
      def execute_alter(table, updates)
        super unless InstantDdlFirst.attempt(table, updates)
      end
  end)
end

module InstantDdlFirst
  # Errors that mean "this operation cannot be done instantly". Anything else is a
  # real problem and must not be swallowed into a silent pt-osc fallback.
  #
  #   1845 ER_ALTER_OPERATION_NOT_SUPPORTED       -- operation cannot be INSTANT
  #   1846 ER_ALTER_OPERATION_NOT_SUPPORTED_REASON -- ... with a reason
  #   1205 ER_LOCK_WAIT_TIMEOUT                    -- could not get the metadata lock quickly
  #   4092 ER_INNODB_MAX_ROW_VERSION               -- instant-column budget exhausted
  ER_LOCK_WAIT_TIMEOUT = 1205

  NOT_INSTANT_ERROR_CODES = [1845, 1846, ER_LOCK_WAIT_TIMEOUT, 4092].freeze

  # A lost metadata-lock race is not an answer about instant-ness, so it is the one
  # error worth asking again about. Twelve tries waiting at most 1s for the lock, a
  # second apart, bound the whole probe to under half a minute: negligible beside the
  # full table copy a wrong "not instant" verdict buys, and short enough that the
  # probe still cannot be the thing that hangs a deploy.
  LOCK_TIMEOUT_ATTEMPTS = 12
  LOCK_TIMEOUT_RETRY_DELAY = 1

  class << self
    # Runs the ALTER with ALGORITHM=INSTANT. Returns true when it succeeded, false
    # when the operation cannot be instant and the caller should fall back.
    def attempt(table, updates)
      return false unless eligible?(updates)

      connection = ActiveRecord::Base.connection
      sql = "ALTER TABLE #{table} #{updates}, ALGORITHM=INSTANT"

      Alterity.disable do
        previous = connection.select_value("SELECT @@SESSION.lock_wait_timeout")
        begin
          connection.execute("SET SESSION lock_wait_timeout = 1")
          execute_with_lock_timeout_retry(connection, sql, table, updates)
        ensure
          # Restore rather than leave the whole migration session at 1s, which would
          # make unrelated later statements fail for a reason nothing explains.
          connection.execute("SET SESSION lock_wait_timeout = #{previous.to_i}") if previous
        end
      end

      log("Applied instantly, skipping pt-online-schema-change: ALTER TABLE #{table} #{updates}")
      true
    rescue ActiveRecord::StatementInvalid => e
      raise unless not_instant?(e)

      if mysql_errno(e) == ER_LOCK_WAIT_TIMEOUT
        log("Metadata lock still unavailable after #{LOCK_TIMEOUT_ATTEMPTS} tries (#{ER_LOCK_WAIT_TIMEOUT}), " \
            "falling back to pt-online-schema-change: ALTER TABLE #{table} #{updates}")
      else
        log("Not an instant operation (#{mysql_errno(e)}), falling back to pt-online-schema-change: ALTER TABLE #{table} #{updates}")
      end
      false
    end

    private
      # Only single-clause ALTERs that do not already pin an algorithm. A
      # caller-specified ALGORITHM= must win, and appending a second one would be
      # invalid SQL. Multi-clause ALTERs are left to pt-osc: one clause being
      # instant-capable says nothing about the others, and a partial application is
      # exactly what must not happen.
      def eligible?(updates)
        text = updates.to_s
        return false if text.blank?
        return false if text.match?(/\bALGORITHM\s*=/i)
        return false if text.match?(/\bLOCK\s*=/i)
        return false if text.include?(",")

        true
      end

      # MySQL validates ALGORITHM=INSTANT while preparing the ALTER, so a statement
      # that hits the lock wait returns with nothing changed and is safe to re-run.
      # Once the tries are spent it re-raises, and the caller makes the same
      # fallback decision it made before the retry existed.
      def execute_with_lock_timeout_retry(connection, sql, table, updates)
        attempt_number = 0
        begin
          attempt_number += 1
          connection.execute(sql)
        rescue ActiveRecord::StatementInvalid => e
          raise unless mysql_errno(e) == ER_LOCK_WAIT_TIMEOUT && attempt_number < LOCK_TIMEOUT_ATTEMPTS

          log("Metadata lock unavailable (#{mysql_errno(e)}), retrying instantly " \
              "(#{attempt_number}/#{LOCK_TIMEOUT_ATTEMPTS}): ALTER TABLE #{table} #{updates}")
          sleep(LOCK_TIMEOUT_RETRY_DELAY)
          retry
        end
      end

      def not_instant?(error)
        NOT_INSTANT_ERROR_CODES.include?(mysql_errno(error))
      end

      def mysql_errno(error)
        cause = error.cause
        cause.respond_to?(:error_number) ? cause.error_number : nil
      end

      def log(message)
        Rails.logger.info("[InstantDdlFirst] #{message}")
        puts "[InstantDdlFirst] #{message}"
      end
  end
end
