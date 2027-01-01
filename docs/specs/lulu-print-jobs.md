# Lulu print jobs

Status: the seller's setup, the buyer's shipping rate, the print jobs and their cancelling are built, behind the `lulu_printing` flag, which is off, and on Lulu's sandbox only. Nothing reads the state of a print job after it is sent yet, and nothing takes Lulu's cost from the seller.

## Problem

A seller can offer a printed edition of an ebook, and checkout then asks for the buyer's address. The seller still has to print and mail each copy. Lulu can do that: it prints a book when one is sold and mails it to the buyer. But a print job costs money, cannot be taken back once production starts, and Lulu does not stop a second job for the same sale. So this page says how a sale becomes exactly one print job.

## What is built

- `Lulu.enabled_for?(product)` is true when the product can have printed editions and `lulu_printing` is on for the seller. It is its own flag, because a seller who mails copies on their own needs `printed_editions` only.
- `Lulu::Api` gets a token, asks for a cost calculation, has files checked, and makes, finds and cancels print jobs. It talks only to `api.sandbox.lulu.com`, where nothing is printed or charged.
- `Lulu::CostQuoteService` returns what Lulu would charge us for the print, the shipping, the fees and the tax, in cents. With the flag off it returns nil and sends nothing. It raises when the parts do not add up to Lulu's total, so a cost that we do not know can never make a quote too low.

- A `LuluEdition` row belongs to one version and holds the format, the two files and what Lulu said about them. The seller sets it up in the product editor, under the printed edition switch. A duplicated product does not copy it.
- `CheckLuluEditionJob` sends the interior to Lulu, saves the page count, the size of the cover, the cost and the shipping rates, and then sends the cover. Each run does one step and starts the next. The row's `revision` changes with every change of the seller, so an old check saves nothing. A check that takes longer than 20 minutes counts as failed.
- `Lulu::LowestPrice` works out the lowest price. The editor shows it and warns.
- `Lulu::ShippingRates` asks Lulu what it costs to print and mail 1 to 10 copies to each of four places, and the edition saves the answers. Checkout and the charge read them, so no buyer waits for Lulu. `RefreshLuluShippingRatesJob` asks again once a week.
- `Purchase::LuluPrinting` refuses a sale that Lulu can't print or that does not pay for its copies, and makes the print jobs when the sale is paid.
- `Lulu::PrintJobService` sends a job once and cancels it after a refund. `ProcessLuluPrintJobJob` runs it, and every 10 minutes looks for jobs that have something left to do.
- `FindUnknownLuluPrintJobsJob` compares Lulu's list with ours once a day.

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

- The cheapest shipping level, `MAIL`, costs the same all over the 48 states. Alaska, Hawaii and the military addresses share a higher rate. Canada and the UK have one rate each. Only the tax on the shipping changes with the city.
- The rate for several copies is not a fixed amount for each copy. `MAIL` ends at a weight: in the US at about 16 copies of a 200-page paperback, or 2 of a 700-page hardcover. Above it, Lulu answers 400.

Tried on the sandbox on 2026-12-31:

- The key for the MD5 of a file is `source_md5sum`. Lulu ignores `source_md5_sum` without a word, so a wrong key means no check. With a wrong MD5 the job ends as `REJECTED`.
- `PUT /print-jobs/{id}/status/` with `{"name": "CANCELED"}` cancels a job. Too late, or a second time, answers 400.
- The list has the newest job first, and takes `created_after`, `page` and `page_size`.
- A state or province that does not fit the postal code answers 400 in the US and Canada. The city holds 30 characters and the title 255.
- The message of a line item can show the signed URL of a file. The message of the job's status does not, so we save only that one.

From Lulu's docs, not tried:

- An answer to a quote can list a handling fee. The total in Lulu's own example leaves it out, Lulu's page about its charges does not name it, and the sandbox never sent one. The quote raises on an answer like that, so ask Lulu about this fee before production.
- With a card on the Lulu account, production starts and the card is charged on its own after `production_delay` (60 to 2,880 minutes). Without a card the job waits as `UNPAID`.
- A job can be cancelled while it is `CREATED`, `UNPAID` or `PRODUCTION_DELAYED`, and not after that.
- Webhooks send `PRINT_JOB_STATUS_CHANGED`, signed with HMAC-SHA256 over the raw body in `Lulu-HMAC-SHA256`. Lulu turns a webhook off after 5 failed deliveries in a row.
- File checks are limited per IP address: 3 a minute for an interior, 6 for a cover.

## One row for each job

`lulu_print_jobs` holds one row for each job:

| Column                                                                        | Why                                                                                                         |
| ----------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `purchase_id`, `base_variant_id`                                              | Unique together, so two workers cannot make the same job. A bundle can hold several printed books.          |
| `external_id`                                                                 | Unique. We send it to Lulu, and it is how we find a job again after a lost answer.                          |
| `lulu_id`                                                                     | Unique, empty until Lulu answers.                                                                           |
| `status`, `status_message`                                                    | `pending`, `submitting` and `refused` are ours. The others are Lulu's own names, in lower case.             |
| `submitted_at`                                                                | When we sent it, so that a lost answer is searched for only after some time.                                |
| `quantity`, `pod_package_id`, `interior_url`, `cover_url` and the MD5 of each | What the buyer bought. A seller who changes the edition a minute later does not change a copy that is sold. |
| `shipping_level`, `quoted_cost_cents`                                         | What the buyer paid for, and what we expected to pay Lulu for it.                                           |

The row has no name, address or phone number. They stay on the purchase, where the erasure of a buyer's data already finds them. Lulu has its own copy, so an erasure must also reach Lulu. That is not built.

One job holds every copy of its purchase (`quantity`). Two different books in one cart are two purchases, so they are two jobs and two parcels, and the buyer pays shipping for both.

There is no second attempt yet. It is needed only when the first one ended without a book (`REJECTED`, `CANCELED` or `ERROR`), and we learn that with the webhooks. It can then be a column `attempt` in the unique index.

## Which sales get a job

A row is made in the same transaction that makes the purchase `successful`. What to print is decided earlier, when the purchase is made: `lulu_copies` on the purchase keeps the version, the number of copies, the files, the format and the cost as the buyer saw them. So a job never prints a file that came after the sale, and a sale that was already open when the flag went off still gets its row.

- **Bundles.** The purchase of the bundle gets one job for each printed book in it, with the copies of the bundle times the copies in it. The price of the bundle has to pay for all of them.
- **Installment plans.** The book is printed on the first payment, and the buyer can stop paying after it. So the first payment alone has to pay for the copy. Otherwise checkout asks the buyer to pay in full. Later payments print nothing.
- **Purchasing power parity** and every other discount: the check looks at what is left of the money, so the reason for a low price does not matter.
- **A seller's own Stripe or PayPal account.** Refused, because the money of these sales goes to the seller and Lulu's bill comes to us.
- **Preorders.** Refused. The cost and the address can change before the release, and a refused charge on that day is too late for the buyer.
- **Test purchases and the recipient's half of a gift.** No job.

## Sending a job once

`Lulu::PrintJobService` takes a row one step further each time.

1. Get a token and build the request first, so that a problem with either changes nothing.
2. Change the row from `pending` to `submitting` under a lock. Only the worker that made the change goes on.
3. Send the job. A 201 saves `lulu_id` and Lulu's status.
4. A 400 means that Lulu made no job. The row becomes `refused`, keeps the reason, and we get a notice. After the cause is fixed, a person sets the row back to `pending`. A 401 also made no job, and the row goes back to `pending`.
5. After any other answer, a timeout or a crash we do not know. The row stays `submitting`, and **nothing is sent again** until 30 minutes later, when a run searches Lulu for our `external_id` and compares it in each result. Found: save its ID. Not found: back to `pending`.
6. Once a day `FindUnknownLuluPrintJobsJob` reads Lulu's jobs of the last two days, and we get a notice of each one that has no row.

Turning the flag off stops all sending, and the rows wait. Cancelling goes on.

## Refunds and cancelling

`production_delay` is the only time in which a refund costs us nothing, so Lulu waits one day before it prints. A full refund or a dispute cancels at once: a `pending` row is never sent, and a job that Lulu still holds is cancelled there. There is no column for the wish to cancel. The service reads the purchase again after each answer of Lulu, so a refund that came while the job was being sent cancels it too.

When Lulu answers that it is too late, the buyer still gets the refund, the cost of the copy is lost, and we get a notice.

- A partial refund cancels nothing, because we cannot tell a price cut from a returned book.
- A dispute that the seller wins after the cancel does not print the book again.
- An address that changes after the job was sent does not reach Lulu.

## Existing editions

An edition that passed its file checks before shipping quotes may lack rates. Checkout cannot sell it until Lulu returns a quote.
When enabling Lulu for a seller with existing editions, run `RefreshLuluShippingRatesJob.perform_async` once.
Check that each printed edition has rates before sending buyers to checkout. The weekly job keeps them current.

## Price

Lulu charges us the same for every copy, also for one that was sold with a discount or for nothing. So checkout refuses a sale when the price and the shipping, without tax, our fees and the share of an affiliate or a collaborator, are less than Lulu's cost for exactly these copies to exactly this place. It looks twice, both times before the buyer is charged: when the purchase is made, and again when the payment account is known, because the card fee depends on it. A few cents are let through, for the rounding of a price in the buyer's currency.

This is not the same as a price below `Lulu::LowestPrice`. That number is for the most expensive place and the highest fee, so the seller can set one price that never fails. A discounted sale below it can still pay for a copy to a cheaper place, and refusing it would help nobody.

Publishing refuses nothing. The seller can change the price or a file after it, and Lulu checks files again after a change, so only checkout can tell. The editor warns the seller.

`Lulu::LowestPrice` is the highest price over the four places of the shipping rates of these. The cost is Lulu's print, fees and tax for one copy without the shipping. Our fees are taken from the shipping that the buyer pays too, so the price also has to cover that part:

- For a sale by the seller: (cost + 80 cents + fees x shipping) / (1 - fees), where the fees are ours and the card's.
- For a sale through Discover: (cost + 30% x shipping) / (1 - 30%).
- For the UK, that price plus VAT when the seller chose prices that include tax, because the VAT then comes out of the price.

A share for an affiliate or a collaborator is not in it, and the editor says so. Checkout counts it.

## Shipping

A buyer of a book that Lulu prints pays what `MAIL` costs us with Lulu's tax on it, in place of the seller's own rate and without a markup.

- The rates are saved for the 48 states, for Alaska, Hawaii and the military addresses, for Canada and for the UK. The ZIP code decides between the first two, because checkout asks for a new total when the ZIP code changes, and not when the state does.
- Lulu’s tax depends on the destination. Checkout uses one quote per region, so the actual tax can differ. Canada uses Moncton, New Brunswick, for both shipping and the minimum price. Verify the sandbox quote before enabling sales.
- The seller's shipping settings still say where the book ships. Lulu's rates say how much it costs, and leave out every other country. Without rates, for example while Lulu checks new pages, checkout refuses the printed copy and the ebook stays on sale. The buyer is then told that we can't print the book right now, and not to try another address.
- More copies than Lulu mails in one parcel are refused, with a message that asks for fewer. A bundle that holds too many copies for a country does not ship to that country.
- Puerto Rico costs more than the other rates, and `MAIL` does not go to Guam. Checkout refuses the ZIP codes of all US territories, so the book does not ship there yet.

## Address and phone number

- `street_address` is one field at checkout and has no limit of 60 characters. `Lulu::Address` splits it at a space into two lines of 30. Checkout refuses a street or a city that does not fit, and a state that does not fit the postal code, because after the sale it is too late. A long name is cut.
- It ships to the US, Canada and the UK only, where Gumroad collects the tax on physical goods (`Product::Shipping::SUPPORTED_COUNTRY_CODES`). Checkout saves a state code for the US and Canada only, and none of the three needs a tax ID of the buyer.
- Checkout asks for no phone number, so we send ours, from `LULU_PHONE_NUMBER`.

## Files

- The seller uploads an interior and a cover. The cover must have the exact size that `/cover-dimensions/` gives for the format and the page count, so it is checked after the interior.
- Print the file that passed. The row keeps its URL and MD5, and `source_md5sum` goes with the job, so that a file that changed is not printed unchecked.
- Nothing is sold while a file did not pass. So turning on "Set up printing with Lulu" stops the sales of a seller who mailed copies before, and a new file or format stops them again. The editor says this next to the switch. Keeping the seller's own rates until the first check passes was the other choice, but then a buyer could pay the seller's rate for a copy that Lulu has to mail.
- A file that the seller replaced stays in S3.
- Lulu fetches the files after the 201, so a signed URL must outlive that check.

## Status and tracking

A webhook tells us which job changed. We check its signature, then read that job from the API, so the order of deliveries does not matter. A scheduled run reads the open jobs too, because Lulu can turn a webhook off.

- `SHIPPED`: save Lulu's tracking URL on the `Shipment` that checkout already creates and call `mark_shipped!`, which mails the buyer.
- `REJECTED`, `ERROR`, or a job that was cancelled at Lulu: no book is coming. Tell the seller and the team, so that the copy is printed again or refunded.

## Next pull requests, in this order

1. Webhooks and tracking, with a second attempt for a job that ended without a book.
2. Lulu's cost taken from the seller's balance, once it is decided who pays Lulu. The production host needs this first.
3. The production host and credentials, last.

## To try in production, with the flag on for our test account only

- A file near 1 GB, and Lulu reading a file from our own storage. Only the sandbox with small files was tried.
- Lulu's limit for quotes. Each check of the inside pages and each weekly refresh asks for up to 40 quotes for one edition, and after a 429 a check starts its quotes again from the first one.
