# frozen_string_literal: true

require "temporalio/workflow"

class PingWorkflow < Temporalio::Workflow::Definition
  def execute
    Temporalio::Workflow.execute_activity(PingActivity, start_to_close_timeout: 30)
  end
end
