# frozen_string_literal: true

require "temporalio/activity"

class PingActivity < Temporalio::Activity::Definition
  def execute
    { "revision" => REVISION, "hostname" => Socket.gethostname }
  end
end
