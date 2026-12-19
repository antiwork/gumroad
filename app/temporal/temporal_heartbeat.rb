# frozen_string_literal: true

# Heartbeats from a side thread while a block runs, so a statement or provider call that takes minutes
# isn't mistaken for a dead worker, and a worker that is gone is noticed within the heartbeat timeout.
# Each beat repeats the latest checkpoint: the server keeps only the last details, so a bare beat
# would erase the point a retry resumes from.
class TemporalHeartbeat
  INTERVAL = 30

  def self.during(*details)
    heartbeat = new(details)
    yield heartbeat
  ensure
    heartbeat&.stop
  end

  def initialize(details)
    @context = Temporalio::Activity::Context.current
    @details = details
    @thread = Thread.new do
      loop do
        sleep INTERVAL
        @context.heartbeat(*@details)
      end
    end
    @thread.report_on_exception = false
  end

  def checkpoint(*details)
    @details = details
    @context.heartbeat(*details)
  end

  def stop
    @thread.kill
  end
end
