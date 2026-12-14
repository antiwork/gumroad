# frozen_string_literal: true

require "temporalio/workflow"

# Smoke test for a deployed worker:
#   TemporalClient.instance.execute_workflow(PingWorkflow, id: "ping-#{SecureRandom.uuid}", task_queue: TemporalClient.task_queue)
class PingWorkflow < Temporalio::Workflow::Definition
  def execute
    Temporalio::Workflow.execute_activity(PingActivity, start_to_close_timeout: 30)
  end
end
