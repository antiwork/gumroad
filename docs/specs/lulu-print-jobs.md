# Lulu print jobs

Status: design. The seller's setup is built, behind the `lulu_printing` flag, which is off, and on Lulu's sandbox only. No code creates a print job yet.

## Problem

A seller can offer a printed edition of an ebook, and checkout then asks for the buyer's address. The seller still has to print and mail each copy. Lulu can do that: it prints a book when one is sold and mails it to the buyer. But a print job costs money, cannot be taken back once production starts, and Lulu does not stop a second job for the same sale. So this page says how a sale becomes exactly one print job, before any code creates one.

## What is built

- `Lulu.enabled_for?(product)` is true when the product can have printed editions and `lulu_printing` is on for the seller. It is its own flag, because a seller who mails copies on their own needs `printed_editions` only.
- `Lulu::Api` gets a token, asks for a cost calculation, and has files checked. It has no method that creates a print job, and it talks only to `api.sandbox.lulu.com`, where nothing is printed or charged.
- `Lulu::CostQuoteService` returns what Lulu would charge us for the print, the shipping, the fees and the tax, in cents. With the flag off it returns nil and sends nothing. It raises when the parts do not add up to Lulu's total, so a cost that we do not know can never make a quote too low.

- A `LuluEdition` row belongs to one version and holds the format, the two files and what Lulu said about them. The seller sets it up in the product editor, under the printed edition switch. A duplicated product does not copy it.
- `CheckLuluEditionJob` sends the interior to Lulu, saves the page count, the size of the cover and the cost, and then sends the cover. Each run does one step and starts the next. The row's `revision` changes with every change of the seller, so an old check saves nothing. A check that takes longer than 20 minutes counts as failed.
- `Lulu::LowestPrice` works out the lowest price. The editor shows it and warns, but nothing refuses a lower price yet.

## What we know about Lulu

Tried on the sandbox on 2026-12-28:

- Two jobs with the same `external_id` are two jobs. There is no idempotency key.
- `GET /print-jobs/` ignores an `external_id` parameter and returns every job. `?search=<external_id>` finds the job, but a list that is read right after a create can miss it.
- A 201 means only that Lulu has the job. Lulu fetches the files afterwards: a cover that it could not fetch made the job `REJECTED` about 3 seconds later. The cost is null at first and arrives about 5 seconds later.
- A job can be cancelled before it is paid. Cancelling it again answers 400.
- A job without a phone number is refused when the Lulu account has none in its profile.
- `street1` and `street2` hold 30 characters each, and the name holds 35. A state is needed in the US, Canada, Australia and at least ten more countries, and a tax ID of the buyer in Brazil and Argentina.
- A quote takes under a second for most countries and over 4 seconds for some.

Tried on the sandbox on 2026-12-29:

- A check of a file starts with no status and ends as `NORMALIZED` or `ERROR`, for the interior after about 10 seconds and for the cover after about 4. Wait for `NORMALIZED`, not for `VALIDATED`.
- Lulu counts the pages of the interior itself, so the seller does not type a page count.
- The reasons of an `ERROR` are plain sentences that a seller can read. Only the one for a file that Lulu could not fetch is not: it shows our signed URL, so we write our own.
- Lulu allows about 3 interior checks and 6 cover checks a minute and answers 429 with an empty body after that.

From Lulu's docs, not tried:

- An answer to a quote can list a handling fee. The total in Lulu's own example leaves it out, Lulu's page about its charges does not name it, and the sandbox never sent one. The quote raises on an answer like that, so ask Lulu about this fee before production.
- With a card on the Lulu account, production starts and the card is charged on its own after `production_delay` (60 to 2,880 minutes). Without a card the job waits as `UNPAID`.
- A job can be cancelled while it is `CREATED`, `UNPAID` or `PRODUCTION_DELAYED`, and not after that.
- Webhooks send `PRINT_JOB_STATUS_CHANGED`, signed with HMAC-SHA256 over the raw body in `Lulu-HMAC-SHA256`. Lulu turns a webhook off after 5 failed deliveries in a row.
- File checks are limited per IP address: 3 a minute for an interior, 6 for a cover.

## One row for each job

A new table, `lulu_print_jobs`, holds one row for each job:

| Column                                              | Why                                                                                |
| --------------------------------------------------- | ---------------------------------------------------------------------------------- |
| `purchase_id`, `attempt`                            | Unique together, so two workers cannot make the same job.                          |
| `external_id`                                       | Unique. We send it to Lulu, and it is how we find a job again after a lost answer. |
| `lulu_id`                                           | Unique, empty until Lulu answers.                                                  |
| `status`, `status_message`                          | `pending`, `submitting`, then Lulu's own names.                                    |
| `shipping_level`, `quoted_cost_cents`, `cost_cents` | What the buyer chose, what we expected to pay, and what Lulu charges.              |
| `cancel_requested_at`                               | A refund that came while the job was being sent.                                   |

The row has no name, address or phone number. They stay on the purchase, where the erasure of a buyer's data already finds them. Lulu has its own copy, so an erasure must also reach Lulu.

One job holds every copy of its purchase (`quantity`). Two different books in one cart are two purchases, so they are two jobs and two parcels, and the buyer pays shipping for both.

A second attempt is allowed only when the first one ended without a book: `REJECTED`, `CANCELED` or `ERROR`.

## Which sales get a job

A row is made in the same transaction that makes the purchase `successful`, when `lulu_printing` is on, the purchase is a printed edition (`is_printed_edition_purchase`), and the version has a Lulu format. That state already leaves out test purchases, preorder authorizations and the recipient's half of a gift, which carries the same address as the paid half. Two cases need their own check:

- Every later charge of an installment plan copies `is_printed_edition_purchase` from the first one. Only the first may print, so skip `is_recurring_subscription_charge`.
- A preorder prints from the purchase that charges the card at the release, not from the authorization.

## Sending a job once

1. The worker locks the row, and goes on only when it is `pending`, the flag is still on, and the purchase is neither refunded nor disputed. It saves `submitting` and commits before it calls Lulu.
2. On a 201 it saves `lulu_id` and the status.
3. On a 400 or 401 there is no job at Lulu. The row keeps the reason, and nothing is sent again until someone fixes the cause.
4. On any other answer, a timeout or a crash we do not know. The row stays `submitting`, and **nothing is sent again** until a later run, some minutes after the call, has searched Lulu for our `external_id` and compared it in each result. Found: save its ID. Not found: back to `pending`.
5. Once a day a job compares Lulu's list with our rows. It reports a job that has no row or a second job with the same `external_id`, while Lulu can still cancel it.

A scheduled run also picks up old `pending` rows, so a lost background job does not lose a copy. Turning the flag off stops all sending, and the rows wait.

## Refunds and cancelling

`production_delay` is the only time in which a refund costs us nothing, so it should be long: one day is the proposal. A full refund or a dispute cancels the job at once. When the row is still `submitting`, it sets `cancel_requested_at`, and the worker cancels as soon as it has `lulu_id`. When Lulu answers that it is too late, the buyer still gets the refund and the cost of the copy is lost.

## Price

Lulu charges us the same for every copy, also for one that was sold with a discount or for nothing. So a printed edition needs a lowest price that covers the print and our fee, and checkout has to refuse a discount that goes below it.

`Lulu::LowestPrice` is the highest price over the US and the UK of these, where the cost is Lulu's print, fees and tax without the shipping:

- For a sale by the seller: (cost + 80 cents) / (1 - our fee - the card fee).
- For a sale through Discover: cost / (1 - 30%).
- For the UK, that price plus VAT, because VAT is part of the price that the buyer sees.

A share for an affiliate or a collaborator is not in it. The PR that creates print jobs has to refuse a sale below the lowest price, with that share counted, before any job can be made.

## Address and phone number

- `street_address` is one field at checkout and has no limit of 60 characters. Split it at a space into two lines of 30. Checkout has to refuse one that does not fit, because after the sale it is too late.
- Start with the US, Canada and the UK, where Gumroad collects the tax on physical goods (`Product::Shipping::SUPPORTED_COUNTRY_CODES`). A printed edition can be sold to any country today, so checkout has to refuse the others for a book that Lulu prints. Checkout saves a state code for the US and Canada only, and none of the three needs a tax ID of the buyer.
- Checkout asks for no phone number. Put ours in the profile of the Lulu account, or ask the buyer for one.

## Files

- The seller uploads an interior and a cover. The cover must have the exact size that `/cover-dimensions/` gives for the format and the page count, so it is checked after the interior.
- Print the file that passed. The row keeps its URL and MD5: send `source_md5_sum` with the job, so that a file that changed is not printed unchecked.
- A file that the seller replaced stays in S3.
- Lulu fetches the files after the 201, so a signed URL must outlive that check.

## Status and tracking

A webhook tells us which job changed. We check its signature, then read that job from the API, so the order of deliveries does not matter. A scheduled run reads the open jobs too, because Lulu can turn a webhook off.

- `SHIPPED`: save Lulu's tracking URL on the `Shipment` that checkout already creates and call `mark_shipped!`, which mails the buyer.
- `REJECTED`, `ERROR`, or a job that was cancelled at Lulu: no book is coming. Tell the seller and the team, so that the copy is printed again or refunded.

## Next pull requests, in this order

1. Shipping rates for buyers, from `/shipping-options/` by country. Checkout must not wait for a live quote.
2. The table, the worker and the cancelling above, still on the sandbox. Publishing, checkout and discounts refuse a book whose files did not pass or whose price is below the lowest one.
3. Webhooks and tracking.
4. The production host and credentials, last.
