# frozen_string_literal: true

require "spec_helper"
require "timeout"

describe PlatformBlock, "blocking a value that other jobs block at the same time" do
  self.use_transactional_tests = false

  let(:value) { { object_type: PlatformBlock::TYPES[:email], object_value: "blocked-by-many-jobs@example.com" } }

  after { PlatformBlock.where(value).delete_all }

  def block_in_thread(admin_id)
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        PlatformBlock.transaction { PlatformBlock.add!(**value, by: admin_id) }
        :blocked
      rescue ActiveRecord::Deadlocked
        :deadlocked
      end
    end
  end

  # Counts only waits on this test database: the MySQL server can be shared with other test runs.
  def wait_for_waiting_jobs(count)
    connection = PlatformBlock.connection
    Timeout.timeout(10) do
      sleep 0.05 until connection.uncached { connection.select_value(<<~SQL) }.to_i == count
        SELECT COUNT(DISTINCT w.REQUESTING_THREAD_ID) FROM performance_schema.data_lock_waits w
        JOIN performance_schema.data_locks l ON l.ENGINE_LOCK_ID = w.REQUESTING_ENGINE_LOCK_ID
        WHERE l.OBJECT_SCHEMA = DATABASE() AND l.OBJECT_NAME = 'platform_blocks'
      SQL
    end
  end

  # If the two waiting jobs ask for a shared lock, MySQL gives it to both when the first job
  # commits. Then each one needs the other to let go before it can update the row: a deadlock.
  def results_of_two_jobs_that_wait_for_a_third
    waiting = []
    PlatformBlock.transaction do
      PlatformBlock.add!(**value, by: 1)
      waiting = [block_in_thread(2), block_in_thread(3)]
      wait_for_waiting_jobs(2)
    end
    waiting.map(&:value)
  ensure
    waiting.each { |job| job.join(10) }
  end

  it "blocks a value that has a row already once for each job" do
    PlatformBlock.add!(**value)

    expect(results_of_two_jobs_that_wait_for_a_third).to eq([:blocked, :blocked])
    expect(PlatformBlock.where(value).sole.blocked_by).to be_in([2, 3])
  end

  it "blocks a new value once for each job" do
    expect(results_of_two_jobs_that_wait_for_a_third).to eq([:blocked, :blocked])
    expect(PlatformBlock.where(value).sole.blocked_by).to be_in([2, 3])
  end
end
