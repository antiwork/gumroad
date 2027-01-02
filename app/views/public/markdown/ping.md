# Gumroad Ping

Gumroad Ping is a simple alert that notifies you in real time whenever one of your products is purchased.

For example, you can use Gumroad Ping to:

- Thank the purchaser publicly on your website.
- Generate QR codes.
- Create an account for them on your own platform.

The ping comes in the form of an HTTP POST request to the URL that you specify in your [account settings](https://gumroad.com/settings/advanced). The payload is x-www-form-urlencoded. Return any 2xx status to acknowledge it; nothing in your response body is read.

Delivery works like this, and it is worth building against rather than inferring:

- Delivery is at least once. The same ping can arrive more than once, so deduplicate.
- Ordering is not guaranteed. A refund ping can reach you before the sale ping it refers to.
- Deduplicate on `sale_id` together with `resource_name`, not on `sale_id` alone. A refund carries the same `sale_id` as the sale it reverses.
- A failed delivery is retried after 1 minute, 3 minutes, 10 minutes and 1 hour, then stops. Only 499, 500, 502, 503 and 504 are retried. Any other non-2xx response is not, and neither is a connection error or a timeout.
- Your endpoint has 5 seconds to respond. Acknowledge first and do your work afterwards.

Deliveries can be dropped once the retries run out, so treat a ping as a trigger rather than as data: take `sale_id`, read the sale back through the API, and reconcile periodically against your own records. A signature tells you the request came from us; it does not make the payload the source of truth.

## Verifying a ping

Signing is off by default. Turn it on in your [account settings](https://gumroad.com/settings/advanced) and we sign every ping we send to your endpoint, with a secret you can rotate there whenever you like. Until you do, the endpoint URL is the only credential on a request, and it leaks through access logs, proxies and browser history.

This covers the pings we send to your Ping URL, including the test ping. Notifications for API resource subscriptions go to your application's own URL, and are not signed with this secret.

A signed ping carries one extra header:

Signature header:

```
X-Gumroad-Signature: t=1751472000,v1=9d0b9b0a...
```

`t` is the Unix time, in seconds, at the moment we sent the request. `v1` is the hex HMAC-SHA256 of `t`, a period, and the request body exactly as it arrived. Sign the raw bytes, not a copy you re-encoded from parsed parameters: form-encoding key order and JSON whitespace both change the bytes, and with them the signature. In the examples below, `t` and `v1` are the strings from the header and the raw body is the unparsed bytes.

Node:

```
const MAX_SKEW_SECONDS = 300;
if (!/^\d+$/.test(t) || Math.abs(Date.now() / 1000 - Number(t)) > MAX_SKEW_SECONDS)
  return res.status(400).send("stale");
const expected = Buffer.from(crypto.createHmac("sha256", secret)
  .update(t + ".").update(rawBody).digest("hex"));
const received = Buffer.from(v1);
// timingSafeEqual throws unless both buffers have the same byte length,
// and a forged v1 can have any.
if (expected.length !== received.length || !crypto.timingSafeEqual(expected, received))
  return res.status(400).send("bad signature");
```

Python:

```
MAX_SKEW_SECONDS = 300
if not (t.isascii() and t.isdigit()) or abs(time.time() - int(t)) > MAX_SKEW_SECONDS:
    abort(400, "stale")
expected = hmac.new(secret.encode(), f"{t}.".encode() + raw_body, hashlib.sha256).hexdigest()
# compare_digest raises on non-ASCII str, so compare bytes.
if not hmac.compare_digest(expected.encode(), v1.encode()):
    abort(400, "bad signature")
```

- Reject a timestamp more than 5 minutes from your own clock. That is what makes a captured request useless later, and a retry always carries a fresh one.
- Compare the two values without short-circuiting. `timingSafeEqual` (Node) and `compare_digest` (Python) are the ones to reach for.
- A retried ping re-signs with a new timestamp, so its signature differs from the attempt before it while the payload stays the same. Deduplicate on `sale_id` and `resource_name`, never on the signature.
- Rotating the secret takes effect immediately: pings signed with the old one stop verifying. Update your endpoint's copy right after rotating, and while the two sides disagree acknowledge with a 2xx and reconcile — a 4xx is not retried, so a rejection drops the ping.

Testing: "Send test ping" in your account settings posts your most recent sale with `test` set to `true`. Refund and dispute pings only fire from real charges. Buying your own product records a test purchase with no charge, which cannot be refunded or disputed. To exercise refund, dispute or dispute_won handlers without moving money, send a test event to that [resource subscription](https://gumroad.com/api#resource-subscriptions).

In each request, Gumroad sends the parameters in the table below.

You can also use our API and [subscribe](https://gumroad.com/api#resource-subscriptions) to be notified of future sales.

You can pass unique URL parameters by adding them to any Gumroad product URL. If passed, they will show up in the url_params dictionary as seen below.

For security reasons we highly recommend that you use an HTTPS endpoint as your URL.

| Parameter | Description |
| --- | --- |
| sale_id | The id of the sale |
| sale_timestamp | The timestamp of the sale |
| order_number | Numeric version of sale_id |
| checkout_id | Shared by every sale from the same checkout, so you can group the products a buyer bought together. Not sent for sales without a checkout, such as membership renewals |
| seller_id | - |
| product_id | - |
| product_permalink | - |
| short_product_id | Unique identifier for the product |
| product_name | - |
| email | The email of the buyer |
| url_params | `{'source_url' : 'https%3A%2F%2Fgumroad.com%2Fwidgets', 'campaignid' : 'c123', 'userid' : '456', 'version' : '1.4.5'}` |
| full_name | If present, the name of the buyer |
| purchaser_id | The id of the purchaser's Gumroad account, if the purchaser has one |
| subscription_id | The id of the subscription, if the purchase is part of a subscription |
| ip_country | If present, the country of the buyer's IP address |
| price | The price paid, in USD cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price |
| price_including_listed_tax_cents | Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top |
| tax_cents | The tax on the sale, in USD cents |
| tax_included_in_price | Whether the tax was inside the listed price. Omitted on a sale without tax |
| currency | The currency the product is listed in. Price and the other amount fields are always USD cents, whatever this value is |
| recurrence | If present, the recurrence of the payment option chosen by the buyer such as 'monthly', 'yearly', etc |
| variants | If present, a dictionary `{'size' : 'large', 'color' : 'red'}` |
| offer_code | If present |
| test | true if you bought your own product, or for a test ping or test event |
| custom_fields | If present, a dictionary `{'name' : 'john smith', 'spouse name' : 'jane smith'}` |
| shipping_information | If present, a dictionary |
| is_recurring_charge | If relevant, a boolean |
| is_preorder_authorization | If relevant, a boolean |
| license_key | If licenses are enabled for the product |
| quantity | - |
| shipping_rate | The shipping paid, in USD cents, if the product is a physical product |
| affiliate | If present, the affiliate's email address |
| affiliate_credit_amount_cents | If present, the amount paid to the affiliate in USD cents |
| is_gift_receiver_purchase | true if a gift, false otherwise |
| gifter_email | Email address of gifter |
| gift_price | The price paid by the gifter, in USD cents |
| gift_price_including_listed_tax_cents | gift_price plus any tax that was inside the listed price. To check that a gifter paid the listed price, compare this, not gift_price |
| refunded | true if this sale has been refunded, false otherwise |
| discover_fee_charged | true if this sale was subject to Gumroad Discover fees, false otherwise |
| can_contact | - |
| referrer | - |
| gumroad_fee | Gumroad's fee, in USD cents |
| card | Payment instrument details |
| resource_name | What the ping is about. `sale` for a purchase, `refund` when the same purchase is later refunded, `access_revoked` or `access_restored` when access to it changes |
| retry_count | Only present on a retried delivery: 1, 2 or 3 |
