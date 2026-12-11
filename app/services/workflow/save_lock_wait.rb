# frozen_string_literal: true

# Bounds how long a workflow save waits for the workflow's row lock. Without a bound, a save that
# overlaps a slow one (the editor re-sends while the first request is still running) waits the
# server's full `innodb_lock_wait_timeout` and then fails as a 500. With it, the save gives up
# after a few seconds and the seller gets an error that says to try again.
module Workflow::SaveLockWait
  LOCK_WAIT_SECONDS = 3
  BUSY_MESSAGE = "Another save for this workflow is still in progress. Please wait a few seconds, then try again."

  class Busy < StandardError
    def initialize(message = BUSY_MESSAGE) = super
  end

  def self.bound
    connection = ActiveRecord::Base.connection
    previous = connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")
    connection.execute("SET SESSION innodb_lock_wait_timeout = #{LOCK_WAIT_SECONDS}")
    begin
      yield
    rescue ActiveRecord::LockWaitTimeout
      raise Busy
    ensure
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{previous.to_i}") if previous.present?
    end
  end
end
