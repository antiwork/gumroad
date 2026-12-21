# Temporal

[Temporal](https://temporal.io) runs multi-step background work as durable workflows. A
workflow records each completed step on the Temporal server; when its worker dies or a deploy
replaces it, another worker replays that history and carries on from the next step. Use it for
long, multi-step work that today needs Sidekiq watchdogs to notice a job died midway.

Everything lives in `app/temporal/`:

- `TemporalClient` connects to the server (`TEMPORAL_ADDRESS`, `TEMPORAL_NAMESPACE`) and names the task queue (`TEMPORAL_TASK_QUEUE`).
- `TemporalWorker` lists the workflows and activities the worker runs. Register new ones in `WORKFLOWS` and `ACTIVITIES`. One process polls three task queues, each with its own number of activity slots: the default queue, which runs every workflow (`TEMPORAL_ACTIVITY_SLOTS`), `post-blast-audiences` (`TEMPORAL_POST_BLAST_AUDIENCE_SLOTS`) and `post-blasts` (`TEMPORAL_POST_BLAST_SLOTS`). Each defaults to 1, and the worker refuses to start unless its database pool holds them all plus a spare connection.
- `PingWorkflow` is a smoke test for a deployed worker.

## Running locally

`make local` starts a Temporal dev server (gRPC on `localhost:7233`, UI on http://localhost:8233)
and `bin/dev` starts `bin/temporal-worker` with the other processes. The worker waits for the
server if it isn't up yet.

Run `TemporalClient.ping` in the Rails console. It returns the worker's revision and hostname.
If no worker polls the queue, the workflow times out after one minute.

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
- Name activities with a string (`execute_activity("SendPostBlastChunkActivity", ...)`), not the class. Outside production the class isn't loaded yet, and autoloading it inside a workflow fails the task.
- Use `Temporalio::Workflow.now`, `Temporalio::Workflow.random` and `Temporalio::Workflow.sleep`, not `Time.now`, `rand` or `sleep`.
- Changing a workflow that has executions in flight needs `Temporalio::Workflow.patched`; otherwise their replay no longer matches history and they stop making progress.

The worker enforces most of this: a workflow that makes an illegal call fails its task instead of
running it.

Activities can run more than once, because a timed-out or failed attempt is retried, so make them
idempotent. Pass IDs between steps rather than Active Record objects.

For long activities, set `heartbeat_timeout` on `Temporalio::Workflow.execute_activity`.
Call `Temporalio::Activity::Context.current.heartbeat` more often than that interval.
Without a heartbeat timeout, Temporal cannot detect a missed heartbeat.

## Post email blasts

`SendPostBlastWorkflow` sends a blast for sellers with the `:temporal_post_blasts` flag. Everyone
else still goes through `SendPostBlastEmailsJob`.

`PostBlastSender.start` starts the workflow directly, once the transaction that created the blast
commits. If the flag is off, or Temporal refuses the start or doesn't answer within 2 seconds, the
blast goes to `SendPostBlastEmailsJob` as before, and new blasts skip Temporal for a minute. The
workflow ID is `post-email-blast-<blast id>`.

`post_email_blasts.sender` records which engine sends a blast, and only the first claim sticks: the
workflow claims it in its first activity, the Sidekiq path before it enqueues. A start call can time
out after the server created the workflow; whichever claims first sends, and the other stops before
sending anything. `PostBlastSender.resume` follows the claim, so a blast never changes engine. Rows
from before the column read as Sidekiq's.

The workflow runs four activities:

1. `LoadPostBlastAudienceActivity`, on `post-blast-audiences`, loads the recipients and stores their ids as the blast's send list in Redis. A retry, or a later run, reuses the list.
2. `AdmitPostBlastActivity` decides the seller's daily large-blast slot. When the slot is taken, the workflow sleeps until the time it returns. A `wake` signal ends the sleep early; `PostBlastQuotaOverride` sends one.
3. `SendPostBlastChunkActivity`, on `post-blasts`, sends one range of the send list, a batch of provider calls at a time. It heartbeats where it got to, so a retry resumes after the last batch handed off. A chunk is retried for about three hours; one that still fails leaves the others sending and fails the run at the end.
4. `FinishPostBlastActivity` stamps the blast complete and clears its Redis state.

Admitting and finishing run on the workflow's own queue.

The primary database is what limits a blast, not Temporal. Every chunk writes `sent_post_emails`,
`email_infos` and `url_redirects` rows, so the number of chunks sending at once across every worker
is the database's budget for blasts: `TEMPORAL_POST_BLAST_SLOTS` times the worker processes. Keep it,
together with the blast slices Sidekiq runs at once, inside what the primary handles (see
antiwork/gumroad-private#6315). More workers must not mean more chunks.

Every chunk of a run is scheduled at once, so the slots set the pace. Chunks of a blast under
50,000 recipients get a higher priority, so a small blast doesn't wait behind a large one's backlog.
A blast of more than 1,000 chunks continues as new after each 1,000.

Before each batch, a chunk holds while `RedisKey.temporal_post_blasts_paused` is set or a replica is
more than 10 seconds behind; each process checks the replicas at most every 5 seconds. A held chunk
keeps heartbeating and keeps its slot, so a hold never lets another chunk start in its place, and it
checks the blast can still send before carrying on. To pause every Temporal blast at its next batch, run
`$redis.set(RedisKey.temporal_post_blasts_paused, 1)`; delete the key to carry on.

The audience, quota and send rules are shared with the Sidekiq path through `PostBlastPreparation`,
`PostBlastQuotaAdmission` and `PostBlastSending`. The Redis keys other code reads stay as they are:
the pending count behind the seller's page, the quota decision and deferral marker, and the audience
snapshot that sizes a waiting blast.

When the post is deleted, unpublished or has its emails turned off, the next activity stops the
blast, cancels the chunks still sending and completes the workflow. To stop a blast by hand, expire
its row; canceling the workflow alone leaves the blast incomplete for the stalled-blast monitor to
resume.

The `progress` query, which the Temporal UI can run, returns the phase and chunk counts. The
stalled-blast monitor counts a running workflow as a live sender, and resumes a failed one as a new
run. While Temporal doesn't answer, it treats the blast as running: the blast stays on Temporal and
carries on when the server is back.

## Testing

`Temporalio::Testing::WorkflowEnvironment.start_local` starts a throwaway server (it downloads
the Temporal CLI on first use). Build the worker against it with
`TemporalWorker.new(client: env.client, task_queue: ...)`, as `spec/temporal/temporal_worker_spec.rb` does.
