# Temporal

[Temporal](https://temporal.io) runs multi-step background work as durable workflows. A
workflow records each completed step on the Temporal server; when its worker dies or a deploy
replaces it, another worker replays that history and carries on from the next step. Use it for
long, multi-step work that today needs Sidekiq watchdogs to notice a job died midway.

Everything lives in `app/temporal/`:

- `TemporalClient` connects to the server (`TEMPORAL_ADDRESS`, `TEMPORAL_NAMESPACE`) and names the task queue (`TEMPORAL_TASK_QUEUE`).
- `TemporalWorker` lists the workflows and activities the worker runs. Register new ones in `WORKFLOWS` and `ACTIVITIES`.
- `PingWorkflow` is a smoke test for a deployed worker.

## Running locally

`make local` starts a Temporal dev server (gRPC on `localhost:7233`, UI on http://localhost:8233)
and `bin/dev` starts `bin/temporal-worker` with the other processes. The worker waits for the
server if it isn't up yet.

## Preview apps

Every preview app runs its own worker against the shared staging server, in its own namespace,
`preview-<app name>`, so previews never run each other's workflows. The worker registers that
namespace when it starts (`TEMPORAL_REGISTER_NAMESPACE`), and the preview reaper deletes it along
with the preview's database. To watch a preview's workflows, open the staging Temporal UI
(`infrastructure/docs/temporal.md` in gumroad-private) and switch to its namespace.

## Writing workflows

Workflows decide what happens; activities do it. A workflow subclasses
`Temporalio::Workflow::Definition` and calls activities with
`Temporalio::Workflow.execute_activity`. An activity subclasses `Temporalio::Activity::Definition`
and is ordinary Rails code: it can query the database, call APIs and send email.

Workflow code is replayed from history, so it must make the same decisions every time it runs:

- No database, network or file calls in a workflow; put them in an activity. Log with `Temporalio::Workflow.logger`, not `Rails.logger`.
- Use `Temporalio::Workflow.now`, `Temporalio::Workflow.random` and `Temporalio::Workflow.sleep`, not `Time.now`, `rand` or `sleep`.
- Changing a workflow that has executions in flight needs `Temporalio::Workflow.patched`; otherwise their replay no longer matches history and they stop making progress.

The worker enforces most of this: a workflow that makes an illegal call fails its task instead of
running it.

Activities can run more than once, because a timed-out or failed attempt is retried, so make them
idempotent. Pass IDs between steps rather than Active Record objects. Activities that run longer
than a few seconds should call `Temporalio::Activity::Context.current.heartbeat` so a dead worker
is noticed quickly.

## Testing

`Temporalio::Testing::WorkflowEnvironment.start_local` starts a throwaway server (it downloads
the Temporal CLI on first use). Build the worker against it with
`TemporalWorker.new(client: env.client, task_queue: ...)`, as `spec/temporal/temporal_worker_spec.rb` does.
