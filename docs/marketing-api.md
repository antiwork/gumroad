# Marketing API v2

All endpoints require the `edit_emails` OAuth scope. The broad legacy `account` scope is not accepted. The seller must pass the same `Marketing::Eligibility` gate the product page uses — `auto_marketing` enabled and not in the holdout; otherwise every endpoint returns HTTP 404. Products and actions are scoped to the token's seller. No scheduler or marketing state lives in the client.

## Endpoints

- `GET /v2/products/:product_id/marketing/recommendations`: returns `{success: true, channels: [...]}` using `Marketing::Recommendations`. Accepts a product external ID or permalink. Only published products; returns the latest action per live channel, and prepares a first one with its tagged link where none exists, without posting. A finished X or Instagram action (`posted`, `failed`) stays the one returned, so a client sees what already went out instead of a fresh draft. A later draft replaces it only once approved.
- `POST /v2/products/:product_id/marketing_actions`, with `channel=x`: the only way to start another post after a finished one. Returns `{success: true, marketing_action: {...}, handle: "..."}`. Reuses an open action, but a new action after a terminal one is a new intent, not a retry. Retry an existing action by its ID. Send `previous_action_id`, the finished action the seller saw, to have the request refused with HTTP 422 when a newer post exists. After a `*_post_result_unknown`, have the seller check their account before creating another.
- `GET /v2/marketing_actions/:id`: returns the action and account handle without creating anything.
- `POST /v2/marketing_actions/:id/approve`: approves the existing row; optional `copy` is validated by the shared model. Requires `idempotency_key` and `confirmation_token` from the reviewed action. This does not post.
- `POST /v2/marketing_actions/:id/execute`: executes the existing approved action through the channel executor. Requires the same keys. Execution is immediate; there is no future-time scheduling API in this version.
- `POST /v2/marketing_actions/:id/cancel`: cancels an unclaimed action; requires its `idempotency_key`. Repeated cancellation returns the same row. Claimed or posted actions cannot be cancelled.

The action includes `id`, `idempotency_key`, `confirmation_token`, `channel`, `status`, `copy`, `post_text`, `link_url`, `image_url`, `external_url`, `error_code`, `approved_at`, and `posted_at`. Keys are opaque; store and return them unchanged. The stable idempotency key derives from the existing persisted key without exposing internal IDs. The confirmation token binds the reviewed text, link and account, and on Instagram the cover image; changes after preview are refused before approval or the outbound claim. An edited approval returns a new confirmation token.

Execute also returns `intent_url` and `connect_path` for the existing reconnect/manual-share fallback. HTTP 200 indicates the action was processed, not necessarily posted: inspect `marketing_action.status` and `error_code`. A permission refusal stays approved for reconnect; an ambiguous outbound result is never resent. Repeated approve/execute requests for a posted action return the same row without a second post.

Validation failures return HTTP 422 with `{success: false, message: "..."}`. Missing authentication returns 401, insufficient scope 403, and missing/foreign resources 404.

## CLI post-publish flow

1. `GET /v2/products/:id/marketing/recommendations` after publishing. Select a live channel and display its `handle`, `action.post_text`, `action.link_url`, and on Instagram `action.image_url`. When `action.status` is already finished, show that result, and create a new action only if the seller asks to post again. Do not approve automatically.
2. After the seller explicitly confirms, `POST /v2/marketing_actions/:action_id/approve` with `idempotency_key` and `confirmation_token` from that preview (and optional seller-edited `copy`).
3. `POST /v2/marketing_actions/:action_id/execute` with the keys from the approve response. Resolve retries with the same action ID; `GET /v2/marketing_actions/:action_id` shows the outcome.
4. Offer cancellation before execution via `POST /v2/marketing_actions/:action_id/cancel`, with `idempotency_key`.

The companion CLI exposes `marketing recommend`, `approve`, `schedule`, `cancel`, and `status`. `schedule` invokes the immediate execute endpoint; it does not accept a future date. Merge and deploy this Rails API before merging/releasing the CLI.

## Instagram

`instagram` is live only for sellers with the `marketing_instagram_posting` flag; for everyone else it stays "coming soon" and its endpoints return the same 422. Use `channel=instagram` wherever `channel=x` is accepted. `handle` is then the Instagram account.

An Instagram post is the product's first cover image, converted to JPEG, with `post_text` as the caption. The recommendation carries `has_image`; without a cover, execute leaves the action approved with `error_code: "instagram_image_missing"` and posts nothing. `connected` is true only when the seller's connection holds a publishing token that has not expired; otherwise execute leaves the action approved with `instagram_publish_permission_missing`, and `connect_path` is where the seller reconnects and allows posting. `intent_url` is always `null`: Instagram has no prefilled share link.

Nothing is public until the final publish call, so `instagram_rejected`, `instagram_image_not_ready` and `instagram_unavailable` all mean nothing was posted. `instagram_post_result_unknown` means the publish call itself went unanswered; as on X, it is never resent.

## Launch email drafts

The live `email` channel prepares a draft for the seller's saved audience. Email execute returns `edit_url` (or `null` when no draft can be prepared), with `intent_url` and `connect_path` set to `null`. It never sends or schedules email; the seller reviews and publishes or schedules in Emails. Cancelled actions and unpublished products return 422 without preparing a draft. Deleting the launch draft continues to decline its recreation.

The recommendation's `draft.state` is `draft`, `scheduled`, or `published` when there is no regular blast. A published draft with a requested regular blast uses that blast's existing `sending`, `waiting`, `incomplete`, or `sent` status. `published` does not mean emailed; `sent` means processing is complete, not confirmed inbox delivery. Open Emails for delivery details.
