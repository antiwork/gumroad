# Lulu print jobs

Status: the seller's setup, the buyer's shipping rate, the print jobs, their cancelling, their tracking, the cost for the seller and the seller's page of a sale are built, behind the `lulu_printing` flag, which is off.

## Problem

A seller can offer a printed edition of an ebook, and checkout then asks for the buyer's address. The seller still has to print and mail each copy. Lulu can do that: it prints a book when one is sold and mails it to the buyer. But a print job costs money, cannot be taken back once production starts, and Lulu does not stop a second job for the same sale. So this page says how a sale becomes exactly one print job.

## What is built

- `Lulu.enabled_for?(product)` is true when the product can have printed editions and `lulu_printing` is on for the seller. It is its own flag, because a seller who mails copies on their own needs `printed_editions` only.
- `Lulu::Api` gets a token, asks for a cost calculation, has files checked, and makes, finds and cancels print jobs. In production it talks to `api.lulu.com`, and everywhere else to `api.sandbox.lulu.com`, where nothing is printed or charged.
- `Lulu::CostQuoteService` returns what Lulu would charge us for the print, the shipping, the fees and the tax, in cents. With the flag off it returns nil and sends nothing. It raises when the parts do not add up to Lulu's total, so a cost that we do not know can never make a quote too low.

- A `LuluEdition` row belongs to one version and holds the format, the two files and what Lulu said about them. The seller sets it up in the product editor, under the printed edition switch. A duplicated product does not copy it.
- `CheckLuluEditionJob` sends the interior to Lulu, saves the page count, the size of the cover, the cost and the shipping rates, and then sends the cover. Each run does one step and starts the next. The row's `revision` changes with every change of the seller, so an old check saves nothing. A check that takes longer than 20 minutes counts as failed.
- `Lulu::LowestPrice` works out the lowest price. The editor shows it and warns.
- `Lulu::ShippingRates` asks Lulu what it costs to print and mail 1 to 10 copies to each of four places, and the edition saves the answers. Checkout and the charge read them, so no buyer waits for Lulu. `RefreshLuluShippingRatesJob` asks again once a week.
- `Purchase::LuluPrinting` refuses a sale that Lulu can't print or that does not pay for its copies, and makes the print jobs when the sale is paid.
- `Lulu::PrintJobService` sends a job once, reads its status and cancels it after a refund. `ProcessLuluPrintJobJob` runs it, and every 10 minutes looks for jobs that have something left to do.
- `ForeignWebhooksController#lulu` takes Lulu's message that a job changed, and starts a run for that job.
- `Purchase#lulu_cost_cents` is what Lulu charges us for the copies of a sale. It is part of our fee. `LuluPrintJob#settle_cost!` gives it back when Lulu did not print the copy.
- `FindUnknownLuluPrintJobsJob` compares Lulu's list and its costs with ours once a day.
- `Purchase#shipped_by_lulu?` is true when the seller has no copy left to send. The seller's page of the sale, the seller's mail about it and the mail of the first parcel all ask it. `LuluPrintJobPresenter` gives the page Lulu's side of each copy.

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

- A webhook message is a POST with `{"topic": "PRINT_JOB_STATUS_CHANGED", "data": <the print job>}`. `Lulu-HMAC-SHA256` is the HMAC-SHA256 of the raw body in lower case hex, and its key is the client secret. The message for `UNPAID` came 3 seconds after the create, and the one for `REJECTED` after one second.
- The status of a rejected job only says that a line item was rejected. The reason is in the line item, next to our signed URL.

Tried on the sandbox on 2027-01-01, with a test card on the account:

- About 10 seconds after `UNPAID`, a job is `PRODUCTION_DELAYED`. Lulu only authorizes the card then. Without a card, the job stays `UNPAID`.
- When `production_delay` ends, the job becomes `PRODUCTION_READY`, Lulu charges the card, and a minute later the job is `IN_PRODUCTION`. Cancelling it then answers 400.
- The sandbox ships the job by itself about 3 minutes later. The answer then has the tracking link in `tracking_urls` of the line item, for `MAIL` too. Nothing is printed.
- Cancelling a job during the delay takes the authorization back, so nothing is charged. The cancelled job still shows its costs.
- Lulu can read a file from our own storage through our signed URL.
- The check of an interior of 1 GB took between 28 seconds and 3 minutes, four times out of five. One check never ended. The editor then tells the seller after 20 minutes to upload the file again.
- 160 quotes, 16 at a time, took 7 seconds, and none was refused.

From Lulu's docs, not tried:

- An answer to a quote can list a handling fee. The total in Lulu's own example leaves it out. Lulu's help center names only the fulfillment fee, which is $0.75 for each order, and the sandbox never sent a handling fee. The quote raises on an answer like that example, so no copy is sold at a price that leaves a fee out.
- `production_delay` can be 60 to 2,880 minutes.
- A job can also be cancelled while it is `CREATED`.
- Lulu sends a message again up to 5 times when we do not answer with a 2xx, and turns a webhook off after 5 failed messages in a row.
- A job can go from `IN_PRODUCTION` to `ERROR`, and Lulu looks at it then. `REJECTED`, `CANCELED` and `SHIPPED` are final, except that some carriers tell Lulu about the arrival (`DELIVERED`).
- In production, a parcel sent with `MAIL` can have no tracking link.
- Requests are limited per IP address: 3 a minute to check an interior, 6 to check a cover, and 1,200 for everything else together. Each check of an interior and each weekly refresh asks for up to 40 quotes for one edition. After a 429, a check starts its quotes again from the first one.

## One row for each job

`lulu_print_jobs` holds one row for each job:

| Column                                                                        | Why                                                                                                         |
| ----------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `purchase_id`, `base_variant_id`, `attempt`                                   | Unique together, so two workers cannot make the same job. A bundle can hold several printed books.          |
| `external_id`                                                                 | Unique. We send it to Lulu, and it is how we find a job again after a lost answer.                          |
| `lulu_id`                                                                     | Unique, empty until Lulu answers.                                                                           |
| `status`, `status_message`                                                    | `pending`, `submitting` and `refused` are ours. The others are Lulu's own names, in lower case.             |
| `submitted_at`                                                                | When we sent it, so that a lost answer is searched for only after some time.                                |
| `quantity`, `pod_package_id`, `interior_url`, `cover_url` and the MD5 of each | What the buyer bought. A seller who changes the edition a minute later does not change a copy that is sold. |
| `shipping_level`, `quoted_cost_cents`                                         | What the buyer paid for, and what we expected to pay Lulu for it.                                           |
| `tracking_url`                                                                | Lulu's link for this parcel. A bundle can have one parcel for each book.                                    |
| `returned_cost_cents`                                                         | What the seller got back because Lulu did not print the copy, so that nobody gets it twice.                 |

The row has no name, address or phone number. They stay on the purchase, where the erasure of a buyer's data already finds them. Lulu has its own copy, and its API can't delete it. So the erasure of a buyer's data names the print jobs that Lulu has, and a person asks Lulu by mail to delete them.

One job holds every copy of its purchase (`quantity`). Two different books in one cart are two purchases, so they are two jobs and two parcels, and the buyer pays shipping for both.

A second attempt is a new row with the next `attempt`, for the same files and the same copies. See "Status and tracking".

## Which sales get a job

A row is made in the same transaction that makes the purchase `successful`. What to print is decided earlier, when the purchase is made: `lulu_copies` on the purchase keeps the version, the number of copies, the files, the format and the cost as the buyer saw them. So a job never prints a file that came after the sale, and a sale that was already open when the flag went off still gets its row.

- **Bundles.** The purchase of the bundle gets one job for each printed book in it, with the copies of the bundle times the copies in it. The price of the bundle has to pay for all of them.
- **Installment plans.** The book is printed on the first payment, and the buyer can stop paying after it. So the first payment alone has to pay for the copy. Otherwise checkout asks the buyer to pay in full. Later payments print nothing.
- **Purchasing power parity** and every other discount: the check looks at what is left of the money, so the reason for a low price does not matter.
- **A seller's own Stripe or PayPal account.** Refused, because the money of these sales goes to the seller and Lulu's bill comes to us. So checkout doesn't offer the seller's PayPal account for a copy that Lulu prints. A seller's Stripe account gets every card payment. While it is connected, buyers can't order the copy, and the editor tells the seller why.
- **Preorders.** Refused. The cost and the address can change before the release, and a refused charge on that day is too late for the buyer.
- **Test purchases and the recipient's half of a gift.** No job.

The buyer can solve some refusals at checkout: with another address, version, price or discount. Then the cart stays, and the page with the refusal has a button back to checkout.

## Sending a job once

`Lulu::PrintJobService` takes a row one step further each time.

1. Get a token and build the request first, so that a problem with either changes nothing.
2. Change the row from `pending` to `submitting` under a lock. Only the worker that made the change goes on.
3. Send the job. A 201 saves `lulu_id` and Lulu's status.
4. A 400 means that Lulu made no job. The row becomes `refused` and keeps the reason, and we and the seller are told. A person can fix the cause and set the row back to `pending`, but has to ask the seller first, because the seller may have refunded the sale or sent a book already. A 401 also made no job, and the row goes back to `pending`.
5. After any other answer, a timeout or a crash we do not know. The row stays `submitting`, and **nothing is sent again** until 30 minutes later, when a run searches Lulu for our `external_id` and compares it in each result. Found: save its ID. Not found: back to `pending`.
6. Once a day `FindUnknownLuluPrintJobsJob` reads Lulu's jobs of the last two days, and we get a notice of each one that has no row.

Turning the flag off stops all sending, and the rows wait. Cancelling goes on.

## Refunds and cancelling

`production_delay` is the only time in which a refund costs us nothing, so Lulu waits one day before it prints. A full refund or a dispute cancels at once: a `pending` row is never sent, and a job that Lulu still holds is cancelled there. There is no column for the wish to cancel. The service reads the purchase again after each answer of Lulu, so a refund that came while the job was being sent cancels it too.

After that day the buyer still gets the refund, and the seller pays for the copy. Lulu can also refuse to cancel a job that it still holds, so the next runs ask again. If Lulu prints the copy in the end, the team gets one notice.

- A partial refund cancels nothing, because we cannot tell a price cut from a returned book.
- A dispute that the seller wins after the cancel does not print the book again.
- An address that changes after the job was sent does not reach Lulu.

## Who pays Lulu

One account of Gumroad pays Lulu for every job, and the seller pays us with the sale. What Lulu quoted for the copies is part of our fee (`fee_cents`), like the card fee that we pay to Stripe. So it comes out of the seller's share when the buyer pays, and the payouts and the seller's reports are right without more code. The other choice was a debit for each job. But we can't collect a debit from a seller who gets the money of each sale straight into a Stripe account.

- **The seller pays the quote, not the bill.** The quotes are for places with a high tax, so the bill is mostly a little lower. We keep what is left, and we pay when the bill is higher. We get a notice when the jobs of two days cost more than their sellers paid.
- **After a refund** the seller still pays for the copy, because Lulu does not take a book back. When Lulu did not print it, the cost goes back into the seller's balance: after a cancel, a refusal or a second rejection.
- **A dispute and a refund for fraud** give our fee back to the seller, and the cost is in it. So we pay for a book that Lulu printed before. A dispute after a partial refund gives back only the fee for the rest of the sale.
- **Affiliates and collaborators** share the cost like the rest of our fee. They get no share of the shipping, so they pay no share of what Lulu charges for it.
- **Our own numbers.** Every report that adds up `fee_cents` has the cost in it. `lulu_cost_cents` tells how much. Only the daily total of our fees and the order of products in Discover leave it out.

## Existing editions

An edition that passed its file checks before shipping quotes may lack rates. Checkout cannot sell it until Lulu returns a quote.
When enabling Lulu for a seller with existing editions, run `RefreshLuluShippingRatesJob.perform_async` once.
Check that each printed edition has rates before sending buyers to checkout. The weekly job keeps them current.

## Price

Lulu charges us the same for every copy, also for one that was sold with a discount or for nothing. So checkout refuses a sale that leaves nothing for the seller. That is the price and the shipping, without tax, the share of an affiliate or a collaborator, and our fees, which hold Lulu's cost for exactly these copies to exactly this place. It looks twice, both times before the buyer is charged: when the purchase is made, and again when the payment is known. The first look counts the fee of a card payment to us. The second one is for Pix, which has a higher fee, and for a payment that would go to the seller's own account.

This is not the same as a price below `Lulu::LowestPrice`. That number is for the most expensive place and the highest fee, so the seller can set one price that never fails. A discounted sale below it can still pay for a copy to a cheaper place, and refusing it would help nobody.

Publishing refuses nothing. The seller can change the price or a file after it, and Lulu checks files again after a change, so only checkout can tell. The editor warns the seller.

`Lulu::LowestPrice` is the highest price over the four places of the shipping rates of these. The cost is Lulu's print, fees and tax for one copy without the shipping, and 6 cents more, so that a price in the buyer's currency can be rounded down. Our fees are taken from the shipping that the buyer pays too, so the price also has to cover that part:

- For a sale by the seller: (cost + 80 cents + fees x shipping) / (1 - fees), where the fees are ours and the card's.
- For a sale through Discover: (cost + 30% x shipping) / (1 - 30%).
- For the UK, that price plus VAT when the seller chose prices that include tax, because the VAT then comes out of the price.

A share for an affiliate or a collaborator is not in it, and the editor says so. Checkout counts it.

## Shipping

A buyer of a book that Lulu prints pays what `MAIL` costs us with Lulu's tax on it, in place of the seller's own rate and without a markup.

- The rates are saved for the 48 states, for Alaska, Hawaii and the military addresses, for Canada and for the UK. The ZIP code decides between the first two, because checkout asks for a new total when the ZIP code changes, and not when the state does.
- Lulu’s tax depends on the destination. Checkout uses one quote per region, so the actual tax can differ. Canada uses Moncton, New Brunswick, for both shipping and the minimum price.
- The seller's shipping settings still say where the book ships. Lulu's rates say how much it costs, and leave out every other country. Without rates, for example while Lulu checks new pages, checkout refuses the printed copy and the ebook stays on sale. The buyer is then told that we can't print the book right now, and not to try another address.
- More copies than Lulu mails in one parcel are refused, with a message that asks for fewer. A bundle that holds too many copies for a country does not ship to that country.
- Puerto Rico costs more than the other rates, and `MAIL` does not go to Guam. Checkout refuses the ZIP codes of all US territories, so the book does not ship there yet.

## Address and phone number

- `street_address` is one field at checkout and has no limit of 60 characters. `Lulu::Address` splits it at a space into two lines of 30. Checkout refuses a street or a city that does not fit, and a state that does not fit the postal code, because after the sale it is too late. A long name is cut.
- It ships to the US, Canada and the UK only, where Gumroad collects the tax on physical goods (`Product::Shipping::SUPPORTED_COUNTRY_CODES`). Checkout saves a state code for the US and Canada only, and none of the three needs a tax ID of the buyer.
- Checkout asks for no phone number, so we send ours, from `LULU_PHONE_NUMBER`.

## Who is told that Lulu gets the address

Lulu gets the name and the shipping address on each order. The subprocessors list (help article 110) says so too.

- **The seller** agrees to it by turning on "Set up printing with Lulu". The editor says this next to the switch. The agreement takes the place of the 30 days' notice that the Data Processing Addendum promises before a new subprocessor. So only the seller can turn it on. A collaborator can change the setup and turn it off. The `created_at` of the `LuluEdition` says when the seller turned it on.
- **The buyer** reads it at checkout, above the address form, with the names of the books that Lulu prints. An offer after "Pay" says it too, because an accepted offer is paid at once when the form already has an address.

## Files

- The seller uploads an interior and a cover. The cover must have the exact size that `/cover-dimensions/` gives for the format and the page count, so it is checked after the interior.
- Print the file that passed. The row keeps its URL and MD5, and `source_md5sum` goes with the job, so that a file that changed is not printed unchecked.
- Nothing is sold while a file did not pass. So turning on "Set up printing with Lulu" stops the sales of a seller who mailed copies before, and a new file or format stops them again. The editor says this next to the switch. Keeping the seller's own rates until the first check passes was the other choice, but then a buyer could pay the seller's rate for a copy that Lulu has to mail.
- A file that the seller replaced stays in S3.
- Lulu fetches the files after the 201, so a signed URL must outlive that check.

## Status and tracking

A webhook tells us which job changed. We check its signature, then read that job from the API. So nothing is saved from the message, and a message that comes late or twice does no harm. The read waits a minute, because Lulu's first message can come before we saved its answer to our request. Each job that did not change for a day is read too, because Lulu can turn a webhook off.

- **`SHIPPED` or `DELIVERED`.** The row saves Lulu's tracking link and the buyer gets a mail, one for each parcel. The first parcel also marks the sale as shipped, unless the seller sends another book of the same bundle. A tracking link that the seller typed stays.
- **`REJECTED`.** Lulu rejects a job before it charges for it, for example when it could not get a file. We make a second attempt on our own. After a second rejection no book is coming.
- **`CANCELED` at Lulu while the sale stands.** No book is coming. We did not ask for it, so there is no second attempt.
- **No book is coming.** The seller gets a mail, and can refund the sale or send a book. We get a notice with the reason.
- **`ERROR`, or `UNPAID` for more than 3 days.** Something at Lulu or our card is stuck. Lulu may still print the book, so the seller is not told. We get a notice each day until it moves.

The address of the webhook is `/lulu-webhook` on the main domain, beside the other webhook addresses. It is registered once for each Lulu account with `POST /webhooks/`.

## What the seller and the buyer see of a sale

- **The seller's page of a sale** says what Lulu does with each copy, until when a full refund cancels it, and what it cost. When Lulu sends everything, the page has no form to mark the sale as shipped and no link to change the address, because a change would not reach Lulu. Both come back when Lulu did not print the copy. In a bundle that also holds books that the seller sends, they stay, next to a note of what Lulu sends. A version that Lulu prints can't be changed either. The mobile app's API refuses the same changes.
- **The seller's mail about the sale** says that Lulu prints and ships the copy.
- **The buyer's receipt** says that we have the copy printed and send a mail when it ships. That mail goes to the giver of a gift, so the receipt of the person who gets the gift promises none.

## Before the flag is on in production

Production needs its own account at Lulu, because the sandbox has separate accounts and keys.

- A card on the account. Without one, Lulu takes the jobs but prints nothing.
- The key and the secret of the account, and our phone number, in the credentials of production: `LULU_CLIENT_KEY`, `LULU_CLIENT_SECRET` and `LULU_PHONE_NUMBER`. While the key or the secret is missing, we send Lulu nothing.
- The webhook, registered for this account.

## To try in production, with the flag on for our test account only

- The shipping rates that Lulu quotes there. Only the ones of the sandbox were read.
- One printed copy of our own test product: its quality, the packing slip and the mail with the tracking link.
