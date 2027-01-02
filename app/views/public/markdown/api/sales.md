# Gumroad API: Sales

### GET /sales

Retrieves all of the successful sales by the authenticated user. Available with the 'view_sales' scope.

```
https://api.gumroad.com/v2/sales
```

#### Parameters:

- **after** (optional, date in form YYYY-MM-DD) - Only return sales after this date
- **before** (optional, date in form YYYY-MM-DD) - Only return sales before this date
- **product_id** (optional) - Filter sales by this product
- **email** (optional) - Filter sales by this email
- **order_id** (optional) - Filter sales by this Order ID
- **checkout_id** (optional) - Return only your sales from this checkout
- **name** (optional) - Filter sales by customer name
- **license_key** (optional) - Filter sales by license key
- **page_key** (optional) - A key representing a page of results. It is given in the response as `next_page_key`. Each page holds up to 100 sales.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **next_page_url** *(string)* — URL for the next page of results
- **next_page_key** *(string)* — Key to pass as page_key for the next page
- **sales** *(array)* — Array of sale objects
  - **id** *(string)* — Unique identifier for the sale
  - **email** *(string)* — Email address of the buyer
  - **seller_id** *(string)* — Unique identifier of the seller
  - **timestamp** *(string)* — Human-readable relative time of the sale
  - **daystamp** *(string)* — Human-readable date and time of the sale
  - **created_at** *(string)* — ISO 8601 timestamp of when the sale was created
  - **product_name** *(string)* — Name of the purchased product
  - **product_has_variants** *(boolean)* — Whether the product has variants
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **tip_cents** *(number)* — Tip amount in USD cents (omitted when no tip was paid)
  - **tax_cents** *(number)* — Tax amount in cents
  - **shipping_cents** *(number)* — Shipping amount in cents
  - **tax_label** *(string)* — Tax type label naming the tax the way the buyer's country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax" (omitted when no tax label applies)
  - **tax_included_in_price** *(boolean)* — Whether the price the buyer saw included the tax (omitted when the purchase was not taxable)
  - **payment_processor** *(string)* — Payment processor for processor-specific fields, either "paypal" or "stripe_connect" (omitted for other processors)
  - **processor_transaction_id** *(string)* — Processor transaction ID for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_cents** *(number)* — Processor fee in cents for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_currency** *(string)* — Currency for the processor fee (omitted when unavailable)
  - **access_revoked** *(boolean)* — Whether access to the purchase has been revoked
  - **preorder_authorization_time** *(string)* — Timestamp of the pre-order authorization (present only for pre-order charges)
  - **variants_price_cents** *(number)* — Additional variant price in cents
  - **review** *(string)* — Review message left by the buyer (omitted when no review message exists)
  - **cancellation_date** *(string)* — Timestamp when the buyer requested subscription cancellation (present only for cancelled subscriptions)
  - **subscription_end_date** *(string)* — Date when the subscription ended or is scheduled to end (present only for ended or scheduled subscriptions)
  - **sent_abandoned_cart_email** *(boolean)* — Whether the purchase was associated with a sent abandoned cart email
  - **utm_source** *(string)* — UTM source for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_medium** *(string)* — UTM medium for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_campaign** *(string)* — UTM campaign for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_term** *(string)* — UTM term for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_content** *(string)* — UTM content for the purchase (omitted when the purchase was not driven by a UTM link)
  - **subscription_duration** *(string | null)* — Subscription billing interval if applicable
  - **buyer_presentment** *(object)* — What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning. (omitted when the buyer was charged in Gumroad's canonical currency (most sales))
    - **currency** *(string)* — Buyer currency code (e.g. "cad")
    - **price_cents** *(number)* — Product price in buyer-currency minor units
    - **tip_cents** *(number)* — Tip in buyer-currency minor units
    - **seller_tax_cents** *(number)* — Seller-remitted tax in buyer-currency minor units
    - **gumroad_tax_cents** *(number)* — Gumroad-remitted tax in buyer-currency minor units
    - **shipping_cents** *(number)* — Shipping in buyer-currency minor units
    - **total_cents** *(number)* — Total charged to the buyer in buyer-currency minor units
    - **fx_rate** *(string | null)* — Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.
    - **refunded_cents** *(number)* — Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).
  - **formatted_display_price** *(string)* — Human-readable display price
  - **formatted_total_price** *(string)* — Human-readable total price
  - **currency_symbol** *(string)* — Currency symbol (e.g. "$")
  - **currency** *(string)* — ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.
  - **amount_refundable_in_currency** *(string)* — Amount still refundable in the sale's currency
  - **product_id** *(string)* — Unique identifier of the product
  - **product_permalink** *(string)* — Short permalink for the product
  - **partially_refunded** *(boolean)* — Whether the sale has been partially refunded
  - **chargedback** *(boolean)* — Whether a chargeback was filed
  - **purchase_email** *(string)* — Email used for the purchase
  - **zip_code** *(string)* — Buyer's ZIP/postal code
  - **paid** *(boolean)* — Whether payment was collected
  - **has_variants** *(boolean)* — Whether the purchase included variants
  - **variants** *(object)* — Key-value map of variant category names to selected options
  - **variants_and_quantity** *(string)* — Formatted string of selected variants and quantity
  - **has_custom_fields** *(boolean)* — Whether custom fields were provided
  - **custom_fields** *(object)* — Key-value map of custom field names to values
  - **order_id** *(number)* — Numeric order identifier
  - **checkout_id** *(string)* — Identifier shared by every sale from the same checkout (omitted when the sale did not come from a checkout, such as a membership renewal)
  - **is_product_physical** *(boolean)* — Whether the product requires shipping
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **is_recurring_billing** *(boolean)* — Whether this is a recurring subscription charge
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **is_following** *(boolean)* — Whether the buyer is following the seller
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **is_additional_contribution** *(boolean)* — Whether this is an additional contribution
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **is_gift_sender_purchase** *(boolean)* — Whether this purchase was sent as a gift
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number (e.g. "**** **** **** 4242")
    - **type** *(string | null)* — Card type (e.g. "visa", "mastercard")
  - **product_rating** *(number | null)* — Rating given by the buyer
  - **reviews_count** *(number)* — Number of reviews on the product
  - **average_rating** *(number)* — Average rating of the product
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **cancelled** *(boolean)* — Whether the subscription was cancelled
  - **ended** *(boolean)* — Whether the subscription has ended
  - **recurring_charge** *(boolean)* — Whether this is a recurring charge
  - **license_key** *(string)* — License key for the purchase
  - **license_id** *(string)* — Unique identifier of the license
  - **license_disabled** *(boolean)* — Whether the license has been disabled
  - **license_uses** *(number)* — Number of times the license key has been activated/verified
  - **affiliate** *(object | null)* — Affiliate details if the sale was referred
    - **email** *(string)* — Affiliate's email address
    - **amount** *(string)* — Formatted affiliate commission amount
  - **offer_code** *(object | null)* — Offer code used for the purchase
    - **code** *(string)* — Offer code string
    - **name** *(string)* — Offer code name (same as code)
    - **displayed_amount_off** *(string)* — Formatted discount amount (e.g. "50%")
  - **quantity** *(number)* — Number of units purchased

cURL example:

```
curl https://api.gumroad.com/v2/sales \
  -d "access_token=ACCESS_TOKEN" \
  -d "before=2021-09-03" \
  -d "after=2020-09-03" \
  -d "product_id=bfi_30HLgGWL8H2wo_Gzlg==" \
  -d "email=calvin@gumroad.com" \
  -d "name=Calvin" \
  -d "license_key=83DB262A-C19D3B06-A5235A6B-8C079166" \
  -X GET
```

Gumroad CLI:

```
gumroad sales list --all \
  --before 2021-09-03 \
  --after 2020-09-03 \
  --product bfi_30HLgGWL8H2wo_Gzlg== \
  --email calvin@gumroad.com
```

Example response:

```
{
  "success": true,
  "next_page_url": "/v2/sales?page_key=20230119081040000000-123456&before=2021-09-03&after=2020-09-03&email=calvin%40gumroad.com",
  "next_page_key": "20230119081040000000-123456",
  "sales": [
    {
      "id": "B28UKN-dvxYabdavG97Y-Q==",
      "email": "calvin@gumroad.com",
      "seller_id": "kL0paVL2SdmJSYsNs-OCMg==",
      "timestamp": "about 2 months ago",
      "daystamp": " 5 Jan 2021 11:38 AM",
      "created_at": "2021-01-05T19:38:56Z",
      "product_name": "Pencil Icon PSD",
      "product_has_variants": true,
      "price": 1000,
      "price_including_listed_tax_cents": 1000,
      "gumroad_fee": 60,
      "tax_cents": 0,
      "shipping_cents": 0,
      "access_revoked": false,
      "variants_price_cents": 0,
      "sent_abandoned_cart_email": false,
      "utm_source": "facebook",
      "utm_medium": "social",
      "utm_campaign": "launch",
      "subscription_duration": "monthly",
      "formatted_display_price": "$10 a month",
      "formatted_total_price": "$10 a month",
      "currency_symbol": "$",
      "currency": "usd",
      "amount_refundable_in_currency": "0",
      "product_id": "32-nPainqpLj1B_WIwVlMw==",
      "product_permalink": "XCBbJ",
      "partially_refunded": false,
      "chargedback": false,
      "purchase_email": "calvin@gumroad.com",
      "zip_code": "625003",
      "paid": false,
      "has_variants": true,
      "variants": {
        "Tier": "Premium"
      },
      "variants_and_quantity": "(Premium)",
      "has_custom_fields": true,
      "custom_fields": {"Twitter handle": "@gumroad"},
      "order_id": 524459995,
      "checkout_id": "nmyQqMhWfRvTJOCTnRYsDg==",
      "is_product_physical": false,
      "purchaser_id": "5530311507811",
      "is_recurring_billing": true,
      "can_contact": true,
      "is_following": false,
      "disputed": false,
      "dispute_won": false,
      "is_additional_contribution": false,
      "discover_fee_charged": false,
      "is_gift_sender_purchase": false,
      "is_gift_receiver_purchase": false,
      "referrer": "https://www.facebook.com",
      "card": {
        "visual": null,
        "type": null
      },
      "product_rating": null,
      "reviews_count": 0,
      "average_rating": 0,
      "subscription_id": "GazW4_NBcQy-o7Gjjng7lw==",
      "cancelled": false,
      "ended": false,
      "recurring_charge": false,
      "license_key": "83DB262A-C19D3B06-A5235A6B-8C079166",
      "license_id": "bEtKQ3Zu9SgNopem0-ZywA==",
      "license_disabled": false,
      "license_uses": 3,
      "affiliate": {
        "email": "affiliate@example.com",
        "amount": "$2.50"
      },
      "quantity": 1
    }, {...}, {...}
  ]
}
```

### GET /sales/:id

Retrieves the details of a sale by this user. Available with the 'view_sales' scope.

```
https://api.gumroad.com/v2/sales/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **sale** *(object)* — The sale object
  - **id** *(string)* — Unique identifier for the sale
  - **email** *(string)* — Email address of the buyer
  - **seller_id** *(string)* — Unique identifier of the seller
  - **timestamp** *(string)* — Human-readable relative time of the sale
  - **daystamp** *(string)* — Human-readable date and time of the sale
  - **created_at** *(string)* — ISO 8601 timestamp of when the sale was created
  - **product_name** *(string)* — Name of the purchased product
  - **product_has_variants** *(boolean)* — Whether the product has variants
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **tip_cents** *(number)* — Tip amount in USD cents (omitted when no tip was paid)
  - **tax_cents** *(number)* — Tax amount in cents
  - **shipping_cents** *(number)* — Shipping amount in cents
  - **tax_label** *(string)* — Tax type label naming the tax the way the buyer's country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax" (omitted when no tax label applies)
  - **tax_included_in_price** *(boolean)* — Whether the price the buyer saw included the tax (omitted when the purchase was not taxable)
  - **payment_processor** *(string)* — Payment processor for processor-specific fields, either "paypal" or "stripe_connect" (omitted for other processors)
  - **processor_transaction_id** *(string)* — Processor transaction ID for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_cents** *(number)* — Processor fee in cents for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_currency** *(string)* — Currency for the processor fee (omitted when unavailable)
  - **access_revoked** *(boolean)* — Whether access to the purchase has been revoked
  - **preorder_authorization_time** *(string)* — Timestamp of the pre-order authorization (present only for pre-order charges)
  - **variants_price_cents** *(number)* — Additional variant price in cents
  - **review** *(string)* — Review message left by the buyer (omitted when no review message exists)
  - **cancellation_date** *(string)* — Timestamp when the buyer requested subscription cancellation (present only for cancelled subscriptions)
  - **subscription_end_date** *(string)* — Date when the subscription ended or is scheduled to end (present only for ended or scheduled subscriptions)
  - **sent_abandoned_cart_email** *(boolean)* — Whether the purchase was associated with a sent abandoned cart email
  - **utm_source** *(string)* — UTM source for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_medium** *(string)* — UTM medium for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_campaign** *(string)* — UTM campaign for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_term** *(string)* — UTM term for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_content** *(string)* — UTM content for the purchase (omitted when the purchase was not driven by a UTM link)
  - **subscription_duration** *(string | null)* — Subscription billing interval if applicable
  - **buyer_presentment** *(object)* — What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning. (omitted when the buyer was charged in Gumroad's canonical currency (most sales))
    - **currency** *(string)* — Buyer currency code (e.g. "cad")
    - **price_cents** *(number)* — Product price in buyer-currency minor units
    - **tip_cents** *(number)* — Tip in buyer-currency minor units
    - **seller_tax_cents** *(number)* — Seller-remitted tax in buyer-currency minor units
    - **gumroad_tax_cents** *(number)* — Gumroad-remitted tax in buyer-currency minor units
    - **shipping_cents** *(number)* — Shipping in buyer-currency minor units
    - **total_cents** *(number)* — Total charged to the buyer in buyer-currency minor units
    - **fx_rate** *(string | null)* — Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.
    - **refunded_cents** *(number)* — Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).
  - **formatted_display_price** *(string)* — Human-readable display price
  - **formatted_total_price** *(string)* — Human-readable total price
  - **currency_symbol** *(string)* — Currency symbol (e.g. "$")
  - **currency** *(string)* — ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.
  - **amount_refundable_in_currency** *(string)* — Amount still refundable in the sale's currency
  - **product_id** *(string)* — Unique identifier of the product
  - **product_permalink** *(string)* — Short permalink for the product
  - **partially_refunded** *(boolean)* — Whether the sale has been partially refunded
  - **chargedback** *(boolean)* — Whether a chargeback was filed
  - **purchase_email** *(string)* — Email used for the purchase
  - **zip_code** *(string)* — Buyer's ZIP/postal code
  - **paid** *(boolean)* — Whether payment was collected
  - **has_variants** *(boolean)* — Whether the purchase included variants
  - **variants** *(object)* — Key-value map of variant category names to selected options
  - **variants_and_quantity** *(string)* — Formatted string of selected variants and quantity
  - **has_custom_fields** *(boolean)* — Whether custom fields were provided
  - **custom_fields** *(object)* — Key-value map of custom field names to values
  - **order_id** *(number)* — Numeric order identifier
  - **checkout_id** *(string)* — Identifier shared by every sale from the same checkout (omitted when the sale did not come from a checkout, such as a membership renewal)
  - **is_product_physical** *(boolean)* — Whether the product requires shipping
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **is_recurring_billing** *(boolean)* — Whether this is a recurring subscription charge
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **is_following** *(boolean)* — Whether the buyer is following the seller
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **is_additional_contribution** *(boolean)* — Whether this is an additional contribution
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **is_gift_sender_purchase** *(boolean)* — Whether this purchase was sent as a gift
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number (e.g. "**** **** **** 4242")
    - **type** *(string | null)* — Card type (e.g. "visa", "mastercard")
  - **product_rating** *(number | null)* — Rating given by the buyer
  - **reviews_count** *(number)* — Number of reviews on the product
  - **average_rating** *(number)* — Average rating of the product
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **cancelled** *(boolean)* — Whether the subscription was cancelled
  - **ended** *(boolean)* — Whether the subscription has ended
  - **recurring_charge** *(boolean)* — Whether this is a recurring charge
  - **license_key** *(string)* — License key for the purchase
  - **license_id** *(string)* — Unique identifier of the license
  - **license_disabled** *(boolean)* — Whether the license has been disabled
  - **license_uses** *(number)* — Number of times the license key has been activated/verified
  - **affiliate** *(object | null)* — Affiliate details if the sale was referred
    - **email** *(string)* — Affiliate's email address
    - **amount** *(string)* — Formatted affiliate commission amount
  - **offer_code** *(object | null)* — Offer code used for the purchase
    - **code** *(string)* — Offer code string
    - **name** *(string)* — Offer code name (same as code)
    - **displayed_amount_off** *(string)* — Formatted discount amount (e.g. "50%")
  - **quantity** *(number)* — Number of units purchased

cURL example:

```
curl https://api.gumroad.com/v2/sales/FO8TXN-dvxYabdavG97Y-Q== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad sales view FO8TXN-dvxYabdavG97Y-Q==
```

Example response:

```
{
  "success": true,
  "sale": {
    "id": "FO8TXN-dvxYabdavG97Y-Q==",
    "email": "calvin@gumroad.com",
    "seller_id": "kL0paVL2SdmJSYsNs-OCMg==",
    "timestamp": "about 2 months ago",
    "daystamp": " 5 Jan 2021 11:38 AM",
    "created_at": "2021-01-05T19:38:56Z",
    "product_name": "Pencil Icon PSD",
    "product_has_variants": true,
    "price": 1000,
    "price_including_listed_tax_cents": 1000,
    "gumroad_fee": 60,
    "tip_cents": 200,
    "tax_cents": 125,
    "shipping_cents": 0,
    "tax_label": "Sales tax",
    "tax_included_in_price": false,
    "payment_processor": "stripe_connect",
    "processor_transaction_id": "ch_1234567890",
    "processor_fee_cents": 59,
    "processor_fee_currency": "usd",
    "access_revoked": false,
    "variants_price_cents": 0,
    "review": "Loved it.",
    "sent_abandoned_cart_email": false,
    "utm_source": "newsletter",
    "utm_medium": "email",
    "utm_campaign": "launch",
    "buyer_presentment": {
      "currency": "cad",
      "price_cents": 1401,
      "tip_cents": 280,
      "seller_tax_cents": 175,
      "gumroad_tax_cents": 0,
      "shipping_cents": 0,
      "total_cents": 1856,
      "fx_rate": "0.7139",
      "refunded_cents": 0
    },
    "subscription_duration": "monthly",
    "formatted_display_price": "$10 a month",
    "formatted_total_price": "$10 a month",
    "currency_symbol": "$",
    "currency": "usd",
    "amount_refundable_in_currency": "0",
    "product_id": "32-nPainqpLj1B_WIwVlMw==",
    "product_permalink": "XCBbJ",
    "partially_refunded": false,
    "chargedback": false,
    "purchase_email": "calvin@gumroad.com",
    "zip_code": "625003",
    "paid": false,
    "has_variants": true,
    "variants": {
      "Tier": "Premium"
    },
    "variants_and_quantity": "(Premium)",
    "has_custom_fields": false,
    "custom_fields": {},
    "order_id": 524459995,
    "checkout_id": "nmyQqMhWfRvTJOCTnRYsDg==",
    "is_product_physical": false,
    "purchaser_id": "5530311507811",
    "is_recurring_billing": true,
    "can_contact": true,
    "is_following": false,
    "disputed": false,
    "dispute_won": false,
    "is_additional_contribution": false,
    "discover_fee_charged": false,
    "is_gift_sender_purchase": false,
    "is_gift_receiver_purchase": false,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "product_rating": null,
    "reviews_count": 0,
    "average_rating": 0,
    "subscription_id": "GazW4_NBcQy-o7Gjjng7lw==",
    "cancelled": false,
    "ended": false,
    "recurring_charge": false,
    "license_key": "83DB262A-C19D3B06-A5235A6B-8C079166",
    "license_id": "bEtKQ3Zu9SgNopem0-ZywA==",
    "license_disabled": false,
    "license_uses": 3,
    "affiliate": {
      "email": "affiliate@example.com",
      "amount": "$2.50"
    },
    "offer_code": {
      "name": "FLAT50",
      "displayed_amount_off": "50%"
    },
    "quantity": 1
  }
}
```

### PUT /sales/:id/mark_as_shipped

Marks a sale as shipped. Available with the 'mark_sales_as_shipped' scope.

```
https://api.gumroad.com/v2/sales/:id/mark_as_shipped
```

#### Parameters:

- **tracking_url** (optional) Full http:// or https:// URL

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **sale** *(object)* — The sale object
  - **id** *(string)* — Unique identifier for the sale
  - **email** *(string)* — Email address of the buyer
  - **seller_id** *(string)* — Unique identifier of the seller
  - **timestamp** *(string)* — Human-readable relative time of the sale
  - **daystamp** *(string)* — Human-readable date and time of the sale
  - **created_at** *(string)* — ISO 8601 timestamp of when the sale was created
  - **product_name** *(string)* — Name of the purchased product
  - **product_has_variants** *(boolean)* — Whether the product has variants
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **tip_cents** *(number)* — Tip amount in USD cents (omitted when no tip was paid)
  - **tax_cents** *(number)* — Tax amount in cents
  - **shipping_cents** *(number)* — Shipping amount in cents
  - **tax_label** *(string)* — Tax type label naming the tax the way the buyer's country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax" (omitted when no tax label applies)
  - **tax_included_in_price** *(boolean)* — Whether the price the buyer saw included the tax (omitted when the purchase was not taxable)
  - **payment_processor** *(string)* — Payment processor for processor-specific fields, either "paypal" or "stripe_connect" (omitted for other processors)
  - **processor_transaction_id** *(string)* — Processor transaction ID for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_cents** *(number)* — Processor fee in cents for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_currency** *(string)* — Currency for the processor fee (omitted when unavailable)
  - **access_revoked** *(boolean)* — Whether access to the purchase has been revoked
  - **preorder_authorization_time** *(string)* — Timestamp of the pre-order authorization (present only for pre-order charges)
  - **variants_price_cents** *(number)* — Additional variant price in cents
  - **review** *(string)* — Review message left by the buyer (omitted when no review message exists)
  - **cancellation_date** *(string)* — Timestamp when the buyer requested subscription cancellation (present only for cancelled subscriptions)
  - **subscription_end_date** *(string)* — Date when the subscription ended or is scheduled to end (present only for ended or scheduled subscriptions)
  - **sent_abandoned_cart_email** *(boolean)* — Whether the purchase was associated with a sent abandoned cart email
  - **utm_source** *(string)* — UTM source for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_medium** *(string)* — UTM medium for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_campaign** *(string)* — UTM campaign for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_term** *(string)* — UTM term for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_content** *(string)* — UTM content for the purchase (omitted when the purchase was not driven by a UTM link)
  - **subscription_duration** *(string | null)* — Subscription billing interval if applicable
  - **buyer_presentment** *(object)* — What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning. (omitted when the buyer was charged in Gumroad's canonical currency (most sales))
    - **currency** *(string)* — Buyer currency code (e.g. "cad")
    - **price_cents** *(number)* — Product price in buyer-currency minor units
    - **tip_cents** *(number)* — Tip in buyer-currency minor units
    - **seller_tax_cents** *(number)* — Seller-remitted tax in buyer-currency minor units
    - **gumroad_tax_cents** *(number)* — Gumroad-remitted tax in buyer-currency minor units
    - **shipping_cents** *(number)* — Shipping in buyer-currency minor units
    - **total_cents** *(number)* — Total charged to the buyer in buyer-currency minor units
    - **fx_rate** *(string | null)* — Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.
    - **refunded_cents** *(number)* — Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).
  - **formatted_display_price** *(string)* — Human-readable display price
  - **formatted_total_price** *(string)* — Human-readable total price
  - **currency_symbol** *(string)* — Currency symbol (e.g. "$")
  - **currency** *(string)* — ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.
  - **amount_refundable_in_currency** *(string)* — Amount still refundable in the sale's currency
  - **product_id** *(string)* — Unique identifier of the product
  - **product_permalink** *(string)* — Short permalink for the product
  - **partially_refunded** *(boolean)* — Whether the sale has been partially refunded
  - **chargedback** *(boolean)* — Whether a chargeback was filed
  - **purchase_email** *(string)* — Email used for the purchase
  - **zip_code** *(string)* — Buyer's ZIP/postal code
  - **paid** *(boolean)* — Whether payment was collected
  - **has_variants** *(boolean)* — Whether the purchase included variants
  - **variants** *(object)* — Key-value map of variant category names to selected options
  - **variants_and_quantity** *(string)* — Formatted string of selected variants and quantity
  - **has_custom_fields** *(boolean)* — Whether custom fields were provided
  - **custom_fields** *(object)* — Key-value map of custom field names to values
  - **order_id** *(number)* — Numeric order identifier
  - **checkout_id** *(string)* — Identifier shared by every sale from the same checkout (omitted when the sale did not come from a checkout, such as a membership renewal)
  - **is_product_physical** *(boolean)* — Whether the product requires shipping
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **is_recurring_billing** *(boolean)* — Whether this is a recurring subscription charge
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **is_following** *(boolean)* — Whether the buyer is following the seller
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **is_additional_contribution** *(boolean)* — Whether this is an additional contribution
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **is_gift_sender_purchase** *(boolean)* — Whether this purchase was sent as a gift
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number (e.g. "**** **** **** 4242")
    - **type** *(string | null)* — Card type (e.g. "visa", "mastercard")
  - **product_rating** *(number | null)* — Rating given by the buyer
  - **reviews_count** *(number)* — Number of reviews on the product
  - **average_rating** *(number)* — Average rating of the product
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **cancelled** *(boolean)* — Whether the subscription was cancelled
  - **ended** *(boolean)* — Whether the subscription has ended
  - **recurring_charge** *(boolean)* — Whether this is a recurring charge
  - **license_key** *(string)* — License key for the purchase
  - **license_id** *(string)* — Unique identifier of the license
  - **license_disabled** *(boolean)* — Whether the license has been disabled
  - **license_uses** *(number)* — Number of times the license key has been activated/verified
  - **affiliate** *(object | null)* — Affiliate details if the sale was referred
    - **email** *(string)* — Affiliate's email address
    - **amount** *(string)* — Formatted affiliate commission amount
  - **offer_code** *(object | null)* — Offer code used for the purchase
    - **code** *(string)* — Offer code string
    - **name** *(string)* — Offer code name (same as code)
    - **displayed_amount_off** *(string)* — Formatted discount amount (e.g. "50%")
  - **quantity** *(number)* — Number of units purchased

cURL example:

```
curl https://api.gumroad.com/v2/sales/A-m3CDDC5dlrSdKZp0RFhA==/mark_as_shipped \
  -d "access_token=ACCESS_TOKEN" \
  -d "tracking_url=https://www.shippingcompany.com/track/t123" \
  -X PUT
```

Gumroad CLI:

```
gumroad sales ship A-m3CDDC5dlrSdKZp0RFhA== \
  --tracking-url https://www.shippingcompany.com/track/t123
```

Example response:

```
{
  "success": true,
  "sale": {
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "email": "calvin@gumroad.com",
    "seller_id": "RkCCaDkPPciPd9155vcaJg==",
    "timestamp": "about 1 month ago",
    "daystamp": "23 Jan 2021 12:23 PM",
    "created_at": "2021-01-23T20:23:21Z",
    "product_name": "classic physical product",
    "product_has_variants": true,
    "price": 2200,
    "price_including_listed_tax_cents": 2200,
    "gumroad_fee": 217,
    "formatted_display_price": "$22",
    "formatted_total_price": "$22",
    "currency_symbol": "$",
    "currency": "usd",
    "amount_refundable_in_currency": "22",
    "product_id": "CCQadnagaqfmKxdHaG5AKQ==",
    "product_permalink": "KHc",
    "refunded": false,
    "partially_refunded": false,
    "chargedback": false,
    "purchase_email": "calvin@gumroad.com",
    "full_name": "Sample Name",
    "street_address": "Sample street",
    "city": "New York",
    "state": "NY",
    "zip_code": "10001",
    "country": "United States",
    "country_iso2": "US",
    "paid": true,
    "has_variants": true,
    "variants": {
      "Format": "Premium"
    },
    "variants_and_quantity": "(Premium)",
    "has_custom_fields": false,
    "custom_fields": {},
    "order_id": 292372715,
    "checkout_id": "Zr0Y3cVwQ9mB7kTtXe5PLA==",
    "is_product_physical": true,
    "purchaser_id": "6225273416381",
    "is_recurring_billing": false,
    "can_contact": true,
    "is_following": false,
    "disputed": false,
    "dispute_won": false,
    "is_additional_contribution": false,
    "discover_fee_charged": false,
    "is_gift_sender_purchase": false,
    "is_gift_receiver_purchase": false,
    "referrer": "direct",
    "card": {
      "visual": "**** **** **** 4242",
      "type": "visa"
    },
    "product_rating": null,
    "reviews_count": 0,
    "average_rating": 0,
    "shipped": true,
    "tracking_url": "https://www.shippingcompany.com/track/t123",
    "license_key": "740A36FE-80134D88-9998290C-1B30910C",
    "license_id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "license_disabled": false,
    "license_uses": 3,
    "sku_id": "6Oo2MGSSagZU5naeWaDaNQ==",
    "sku_external_id": "6Oo2MGSS1gaU5a5eWaDaNQ==",
    "affiliate": {
      "email": "affiliate@example.com",
      "amount": "$2.50"
    },
    "quantity": 1
  }
}
```

### PUT /sales/:id/refund

Refunds a sale. Available with the 'edit_sales' scope.

```
https://api.gumroad.com/v2/sales/:id/refund
```

#### Parameters:

- **amount_cents** (optional) - Amount to refund, in minor units of the sale's listed currency — the `currency` field on the sale object, not the buyer's local currency. Every listed currency has 100 minor units except `jpy`, which has none (whole yen), so for most sales 200 means 2.00 of that currency, but for a JPY sale 200 means ¥200. If set, issue partial refund by this amount. If not set, issue full refund. You can issue multiple partial refunds per sale until it is fully refunded.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **sale** *(object)* — The sale object
  - **id** *(string)* — Unique identifier for the sale
  - **email** *(string)* — Email address of the buyer
  - **seller_id** *(string)* — Unique identifier of the seller
  - **timestamp** *(string)* — Human-readable relative time of the sale
  - **daystamp** *(string)* — Human-readable date and time of the sale
  - **created_at** *(string)* — ISO 8601 timestamp of when the sale was created
  - **product_name** *(string)* — Name of the purchased product
  - **product_has_variants** *(boolean)* — Whether the product has variants
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **tip_cents** *(number)* — Tip amount in USD cents (omitted when no tip was paid)
  - **tax_cents** *(number)* — Tax amount in cents
  - **shipping_cents** *(number)* — Shipping amount in cents
  - **tax_label** *(string)* — Tax type label naming the tax the way the buyer's country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax" (omitted when no tax label applies)
  - **tax_included_in_price** *(boolean)* — Whether the price the buyer saw included the tax (omitted when the purchase was not taxable)
  - **payment_processor** *(string)* — Payment processor for processor-specific fields, either "paypal" or "stripe_connect" (omitted for other processors)
  - **processor_transaction_id** *(string)* — Processor transaction ID for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_cents** *(number)* — Processor fee in cents for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_currency** *(string)* — Currency for the processor fee (omitted when unavailable)
  - **access_revoked** *(boolean)* — Whether access to the purchase has been revoked
  - **preorder_authorization_time** *(string)* — Timestamp of the pre-order authorization (present only for pre-order charges)
  - **variants_price_cents** *(number)* — Additional variant price in cents
  - **review** *(string)* — Review message left by the buyer (omitted when no review message exists)
  - **cancellation_date** *(string)* — Timestamp when the buyer requested subscription cancellation (present only for cancelled subscriptions)
  - **subscription_end_date** *(string)* — Date when the subscription ended or is scheduled to end (present only for ended or scheduled subscriptions)
  - **sent_abandoned_cart_email** *(boolean)* — Whether the purchase was associated with a sent abandoned cart email
  - **utm_source** *(string)* — UTM source for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_medium** *(string)* — UTM medium for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_campaign** *(string)* — UTM campaign for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_term** *(string)* — UTM term for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_content** *(string)* — UTM content for the purchase (omitted when the purchase was not driven by a UTM link)
  - **subscription_duration** *(string | null)* — Subscription billing interval if applicable
  - **buyer_presentment** *(object)* — What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning. (omitted when the buyer was charged in Gumroad's canonical currency (most sales))
    - **currency** *(string)* — Buyer currency code (e.g. "cad")
    - **price_cents** *(number)* — Product price in buyer-currency minor units
    - **tip_cents** *(number)* — Tip in buyer-currency minor units
    - **seller_tax_cents** *(number)* — Seller-remitted tax in buyer-currency minor units
    - **gumroad_tax_cents** *(number)* — Gumroad-remitted tax in buyer-currency minor units
    - **shipping_cents** *(number)* — Shipping in buyer-currency minor units
    - **total_cents** *(number)* — Total charged to the buyer in buyer-currency minor units
    - **fx_rate** *(string | null)* — Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.
    - **refunded_cents** *(number)* — Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).
  - **formatted_display_price** *(string)* — Human-readable display price
  - **formatted_total_price** *(string)* — Human-readable total price
  - **currency_symbol** *(string)* — Currency symbol (e.g. "$")
  - **currency** *(string)* — ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.
  - **amount_refundable_in_currency** *(string)* — Amount still refundable in the sale's currency
  - **product_id** *(string)* — Unique identifier of the product
  - **product_permalink** *(string)* — Short permalink for the product
  - **partially_refunded** *(boolean)* — Whether the sale has been partially refunded
  - **chargedback** *(boolean)* — Whether a chargeback was filed
  - **purchase_email** *(string)* — Email used for the purchase
  - **zip_code** *(string)* — Buyer's ZIP/postal code
  - **paid** *(boolean)* — Whether payment was collected
  - **has_variants** *(boolean)* — Whether the purchase included variants
  - **variants** *(object)* — Key-value map of variant category names to selected options
  - **variants_and_quantity** *(string)* — Formatted string of selected variants and quantity
  - **has_custom_fields** *(boolean)* — Whether custom fields were provided
  - **custom_fields** *(object)* — Key-value map of custom field names to values
  - **order_id** *(number)* — Numeric order identifier
  - **checkout_id** *(string)* — Identifier shared by every sale from the same checkout (omitted when the sale did not come from a checkout, such as a membership renewal)
  - **is_product_physical** *(boolean)* — Whether the product requires shipping
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **is_recurring_billing** *(boolean)* — Whether this is a recurring subscription charge
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **is_following** *(boolean)* — Whether the buyer is following the seller
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **is_additional_contribution** *(boolean)* — Whether this is an additional contribution
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **is_gift_sender_purchase** *(boolean)* — Whether this purchase was sent as a gift
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number (e.g. "**** **** **** 4242")
    - **type** *(string | null)* — Card type (e.g. "visa", "mastercard")
  - **product_rating** *(number | null)* — Rating given by the buyer
  - **reviews_count** *(number)* — Number of reviews on the product
  - **average_rating** *(number)* — Average rating of the product
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **cancelled** *(boolean)* — Whether the subscription was cancelled
  - **ended** *(boolean)* — Whether the subscription has ended
  - **recurring_charge** *(boolean)* — Whether this is a recurring charge
  - **license_key** *(string)* — License key for the purchase
  - **license_id** *(string)* — Unique identifier of the license
  - **license_disabled** *(boolean)* — Whether the license has been disabled
  - **license_uses** *(number)* — Number of times the license key has been activated/verified
  - **affiliate** *(object | null)* — Affiliate details if the sale was referred
    - **email** *(string)* — Affiliate's email address
    - **amount** *(string)* — Formatted affiliate commission amount
  - **offer_code** *(object | null)* — Offer code used for the purchase
    - **code** *(string)* — Offer code string
    - **name** *(string)* — Offer code name (same as code)
    - **displayed_amount_off** *(string)* — Formatted discount amount (e.g. "50%")
  - **quantity** *(number)* — Number of units purchased

cURL example:

```
curl https://api.gumroad.com/v2/sales/A-m3CDDC5dlrSdKZp0RFhA==/refund \
  -d "access_token=ACCESS_TOKEN" \
  -d "amount_cents=200" \
  -X PUT
```

Gumroad CLI:

```
gumroad sales refund A-m3CDDC5dlrSdKZp0RFhA== --amount 2.00
```

Example response:

```
{
  "success": true,
  "sale": {
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "email": "calvin@gumroad.com",
    "seller_id": "RkCCODaPPciPd9155vcQJg==",
    "timestamp": "about 1 month ago",
    "daystamp": "23 Jan 2021 10:24 AM",
    "created_at": "2021-01-23T18:24:07Z",
    "product_name": "Pencil Icon PSD",
    "product_has_variants": false,
    "price": 1000,
    "price_including_listed_tax_cents": 1000,
    "gumroad_fee": 115,
    "formatted_display_price": "$10",
    "formatted_total_price": "$10",
    "currency_symbol": "$",
    "currency": "usd",
    "amount_refundable_in_currency": "8",
    "product_id": "e7xqFa2WL0E-qJlQ4WYJxA==",
    "product_permalink": "RSE",
    "refunded": false,
    "partially_refunded": true,
    "chargedback": false,
    "purchase_email": "calvin@gumroad.com",
    "street_address": "",
    "city": "",
    "state": "AA",
    "zip_code": "67600",
    "paid": true,
    "has_variants": false,
    "variants_and_quantity": "",
    "has_custom_fields": false,
    "custom_fields": {},
    "order_id": 343932147,
    "checkout_id": "uF2sGd8JxHq4NnKoRb1WCQ==",
    "is_product_physical": false,
    "is_recurring_billing": false,
    "can_contact": true,
    "is_following": false,
    "disputed": false,
    "dispute_won": false,
    "is_additional_contribution": false,
    "discover_fee_charged": false,
    "is_gift_sender_purchase": false,
    "is_gift_receiver_purchase": false,
    "referrer": "direct",
    "card": {
      "visual": "**** **** **** 4242",
      "type": "visa"
    },
    "product_rating": null,
    "reviews_count": 0,
    "average_rating": 0,
    "affiliate": {
      "email": "affiliate@example.com",
      "amount": "$2.50"
    },
    "quantity": 1
  }
}
```

### PUT /sales/:id/revoke_access

Revokes the buyer's access to a sale without refunding it. The sale stays in the seller's records and the buyer loses library/download access. Same rules as the dashboard Customers page: refused for refunded sales, physical products, and subscriptions. Available with the 'edit_sales' scope.

```
https://api.gumroad.com/v2/sales/:id/revoke_access
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **sale** *(object)* — The sale object
  - **id** *(string)* — Unique identifier for the sale
  - **email** *(string)* — Email address of the buyer
  - **seller_id** *(string)* — Unique identifier of the seller
  - **timestamp** *(string)* — Human-readable relative time of the sale
  - **daystamp** *(string)* — Human-readable date and time of the sale
  - **created_at** *(string)* — ISO 8601 timestamp of when the sale was created
  - **product_name** *(string)* — Name of the purchased product
  - **product_has_variants** *(boolean)* — Whether the product has variants
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **tip_cents** *(number)* — Tip amount in USD cents (omitted when no tip was paid)
  - **tax_cents** *(number)* — Tax amount in cents
  - **shipping_cents** *(number)* — Shipping amount in cents
  - **tax_label** *(string)* — Tax type label naming the tax the way the buyer's country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax" (omitted when no tax label applies)
  - **tax_included_in_price** *(boolean)* — Whether the price the buyer saw included the tax (omitted when the purchase was not taxable)
  - **payment_processor** *(string)* — Payment processor for processor-specific fields, either "paypal" or "stripe_connect" (omitted for other processors)
  - **processor_transaction_id** *(string)* — Processor transaction ID for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_cents** *(number)* — Processor fee in cents for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_currency** *(string)* — Currency for the processor fee (omitted when unavailable)
  - **access_revoked** *(boolean)* — Whether access to the purchase has been revoked
  - **preorder_authorization_time** *(string)* — Timestamp of the pre-order authorization (present only for pre-order charges)
  - **variants_price_cents** *(number)* — Additional variant price in cents
  - **review** *(string)* — Review message left by the buyer (omitted when no review message exists)
  - **cancellation_date** *(string)* — Timestamp when the buyer requested subscription cancellation (present only for cancelled subscriptions)
  - **subscription_end_date** *(string)* — Date when the subscription ended or is scheduled to end (present only for ended or scheduled subscriptions)
  - **sent_abandoned_cart_email** *(boolean)* — Whether the purchase was associated with a sent abandoned cart email
  - **utm_source** *(string)* — UTM source for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_medium** *(string)* — UTM medium for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_campaign** *(string)* — UTM campaign for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_term** *(string)* — UTM term for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_content** *(string)* — UTM content for the purchase (omitted when the purchase was not driven by a UTM link)
  - **subscription_duration** *(string | null)* — Subscription billing interval if applicable
  - **buyer_presentment** *(object)* — What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning. (omitted when the buyer was charged in Gumroad's canonical currency (most sales))
    - **currency** *(string)* — Buyer currency code (e.g. "cad")
    - **price_cents** *(number)* — Product price in buyer-currency minor units
    - **tip_cents** *(number)* — Tip in buyer-currency minor units
    - **seller_tax_cents** *(number)* — Seller-remitted tax in buyer-currency minor units
    - **gumroad_tax_cents** *(number)* — Gumroad-remitted tax in buyer-currency minor units
    - **shipping_cents** *(number)* — Shipping in buyer-currency minor units
    - **total_cents** *(number)* — Total charged to the buyer in buyer-currency minor units
    - **fx_rate** *(string | null)* — Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.
    - **refunded_cents** *(number)* — Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).
  - **formatted_display_price** *(string)* — Human-readable display price
  - **formatted_total_price** *(string)* — Human-readable total price
  - **currency_symbol** *(string)* — Currency symbol (e.g. "$")
  - **currency** *(string)* — ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.
  - **amount_refundable_in_currency** *(string)* — Amount still refundable in the sale's currency
  - **product_id** *(string)* — Unique identifier of the product
  - **product_permalink** *(string)* — Short permalink for the product
  - **partially_refunded** *(boolean)* — Whether the sale has been partially refunded
  - **chargedback** *(boolean)* — Whether a chargeback was filed
  - **purchase_email** *(string)* — Email used for the purchase
  - **zip_code** *(string)* — Buyer's ZIP/postal code
  - **paid** *(boolean)* — Whether payment was collected
  - **has_variants** *(boolean)* — Whether the purchase included variants
  - **variants** *(object)* — Key-value map of variant category names to selected options
  - **variants_and_quantity** *(string)* — Formatted string of selected variants and quantity
  - **has_custom_fields** *(boolean)* — Whether custom fields were provided
  - **custom_fields** *(object)* — Key-value map of custom field names to values
  - **order_id** *(number)* — Numeric order identifier
  - **checkout_id** *(string)* — Identifier shared by every sale from the same checkout (omitted when the sale did not come from a checkout, such as a membership renewal)
  - **is_product_physical** *(boolean)* — Whether the product requires shipping
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **is_recurring_billing** *(boolean)* — Whether this is a recurring subscription charge
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **is_following** *(boolean)* — Whether the buyer is following the seller
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **is_additional_contribution** *(boolean)* — Whether this is an additional contribution
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **is_gift_sender_purchase** *(boolean)* — Whether this purchase was sent as a gift
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number (e.g. "**** **** **** 4242")
    - **type** *(string | null)* — Card type (e.g. "visa", "mastercard")
  - **product_rating** *(number | null)* — Rating given by the buyer
  - **reviews_count** *(number)* — Number of reviews on the product
  - **average_rating** *(number)* — Average rating of the product
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **cancelled** *(boolean)* — Whether the subscription was cancelled
  - **ended** *(boolean)* — Whether the subscription has ended
  - **recurring_charge** *(boolean)* — Whether this is a recurring charge
  - **license_key** *(string)* — License key for the purchase
  - **license_id** *(string)* — Unique identifier of the license
  - **license_disabled** *(boolean)* — Whether the license has been disabled
  - **license_uses** *(number)* — Number of times the license key has been activated/verified
  - **affiliate** *(object | null)* — Affiliate details if the sale was referred
    - **email** *(string)* — Affiliate's email address
    - **amount** *(string)* — Formatted affiliate commission amount
  - **offer_code** *(object | null)* — Offer code used for the purchase
    - **code** *(string)* — Offer code string
    - **name** *(string)* — Offer code name (same as code)
    - **displayed_amount_off** *(string)* — Formatted discount amount (e.g. "50%")
  - **quantity** *(number)* — Number of units purchased

cURL example:

```
curl https://api.gumroad.com/v2/sales/FO8TXN-dvxYabdavG97Y-Q==/revoke_access \
  -d "access_token=ACCESS_TOKEN" \
  -X PUT
```

Example response:

```
{
  "success": true,
  "sale": {
    "id": "FO8TXN-dvxYabdavG97Y-Q==",
    "email": "calvin@gumroad.com",
    "access_revoked": true
  }
}
```

### PUT /sales/:id/undo_revoke_access

Restores the buyer's access to a sale that was previously revoked. Available with the 'edit_sales' scope.

```
https://api.gumroad.com/v2/sales/:id/undo_revoke_access
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **sale** *(object)* — The sale object
  - **id** *(string)* — Unique identifier for the sale
  - **email** *(string)* — Email address of the buyer
  - **seller_id** *(string)* — Unique identifier of the seller
  - **timestamp** *(string)* — Human-readable relative time of the sale
  - **daystamp** *(string)* — Human-readable date and time of the sale
  - **created_at** *(string)* — ISO 8601 timestamp of when the sale was created
  - **product_name** *(string)* — Name of the purchased product
  - **product_has_variants** *(boolean)* — Whether the product has variants
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **tip_cents** *(number)* — Tip amount in USD cents (omitted when no tip was paid)
  - **tax_cents** *(number)* — Tax amount in cents
  - **shipping_cents** *(number)* — Shipping amount in cents
  - **tax_label** *(string)* — Tax type label naming the tax the way the buyer's country does, such as "VAT", "GST", "CT", "Service tax", or "Sales tax" (omitted when no tax label applies)
  - **tax_included_in_price** *(boolean)* — Whether the price the buyer saw included the tax (omitted when the purchase was not taxable)
  - **payment_processor** *(string)* — Payment processor for processor-specific fields, either "paypal" or "stripe_connect" (omitted for other processors)
  - **processor_transaction_id** *(string)* — Processor transaction ID for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_cents** *(number)* — Processor fee in cents for PayPal marketplace and Stripe Connect sales (omitted when unavailable)
  - **processor_fee_currency** *(string)* — Currency for the processor fee (omitted when unavailable)
  - **access_revoked** *(boolean)* — Whether access to the purchase has been revoked
  - **preorder_authorization_time** *(string)* — Timestamp of the pre-order authorization (present only for pre-order charges)
  - **variants_price_cents** *(number)* — Additional variant price in cents
  - **review** *(string)* — Review message left by the buyer (omitted when no review message exists)
  - **cancellation_date** *(string)* — Timestamp when the buyer requested subscription cancellation (present only for cancelled subscriptions)
  - **subscription_end_date** *(string)* — Date when the subscription ended or is scheduled to end (present only for ended or scheduled subscriptions)
  - **sent_abandoned_cart_email** *(boolean)* — Whether the purchase was associated with a sent abandoned cart email
  - **utm_source** *(string)* — UTM source for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_medium** *(string)* — UTM medium for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_campaign** *(string)* — UTM campaign for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_term** *(string)* — UTM term for the purchase (omitted when the purchase was not driven by a UTM link)
  - **utm_content** *(string)* — UTM content for the purchase (omitted when the purchase was not driven by a UTM link)
  - **subscription_duration** *(string | null)* — Subscription billing interval if applicable
  - **buyer_presentment** *(object)* — What the buyer was actually charged when the sale was charged in their local currency. All amounts are in `currency`'s minor units (cents for most currencies; whole units for zero-decimal currencies such as JPY, where 1441 means ¥1,441), not seller revenue — canonical fields like `price` keep their USD accounting meaning. (omitted when the buyer was charged in Gumroad's canonical currency (most sales))
    - **currency** *(string)* — Buyer currency code (e.g. "cad")
    - **price_cents** *(number)* — Product price in buyer-currency minor units
    - **tip_cents** *(number)* — Tip in buyer-currency minor units
    - **seller_tax_cents** *(number)* — Seller-remitted tax in buyer-currency minor units
    - **gumroad_tax_cents** *(number)* — Gumroad-remitted tax in buyer-currency minor units
    - **shipping_cents** *(number)* — Shipping in buyer-currency minor units
    - **total_cents** *(number)* — Total charged to the buyer in buyer-currency minor units
    - **fx_rate** *(string | null)* — Exchange rate used for the charge: USD per 1 unit of `currency` (canonical USD amounts were divided by this rate to produce the buyer-currency amounts, so the rate is below 1 when the buyer currency is weaker than USD). A decimal string to avoid float precision loss; null when no rate was recorded for the charge.
    - **refunded_cents** *(number)* — Amount returned to the buyer so far, in buyer-currency minor units. Summed from the buyer-currency amounts snapshotted on each effective refund; refunds recorded without a buyer-currency snapshot contribute 0 (their canonical USD amounts still appear in the top-level refund fields).
  - **formatted_display_price** *(string)* — Human-readable display price
  - **formatted_total_price** *(string)* — Human-readable total price
  - **currency_symbol** *(string)* — Currency symbol (e.g. "$")
  - **currency** *(string)* — ISO code of the currency the sale is denominated in (e.g. "usd", "jpy"). This is the currency `amount_cents` is read in when refunding, so it also tells you how many minor units an amount has — JPY has none, so `amount_cents=25` refunds ¥25.
  - **amount_refundable_in_currency** *(string)* — Amount still refundable in the sale's currency
  - **product_id** *(string)* — Unique identifier of the product
  - **product_permalink** *(string)* — Short permalink for the product
  - **partially_refunded** *(boolean)* — Whether the sale has been partially refunded
  - **chargedback** *(boolean)* — Whether a chargeback was filed
  - **purchase_email** *(string)* — Email used for the purchase
  - **zip_code** *(string)* — Buyer's ZIP/postal code
  - **paid** *(boolean)* — Whether payment was collected
  - **has_variants** *(boolean)* — Whether the purchase included variants
  - **variants** *(object)* — Key-value map of variant category names to selected options
  - **variants_and_quantity** *(string)* — Formatted string of selected variants and quantity
  - **has_custom_fields** *(boolean)* — Whether custom fields were provided
  - **custom_fields** *(object)* — Key-value map of custom field names to values
  - **order_id** *(number)* — Numeric order identifier
  - **checkout_id** *(string)* — Identifier shared by every sale from the same checkout (omitted when the sale did not come from a checkout, such as a membership renewal)
  - **is_product_physical** *(boolean)* — Whether the product requires shipping
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **is_recurring_billing** *(boolean)* — Whether this is a recurring subscription charge
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **is_following** *(boolean)* — Whether the buyer is following the seller
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **is_additional_contribution** *(boolean)* — Whether this is an additional contribution
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **is_gift_sender_purchase** *(boolean)* — Whether this purchase was sent as a gift
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number (e.g. "**** **** **** 4242")
    - **type** *(string | null)* — Card type (e.g. "visa", "mastercard")
  - **product_rating** *(number | null)* — Rating given by the buyer
  - **reviews_count** *(number)* — Number of reviews on the product
  - **average_rating** *(number)* — Average rating of the product
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **cancelled** *(boolean)* — Whether the subscription was cancelled
  - **ended** *(boolean)* — Whether the subscription has ended
  - **recurring_charge** *(boolean)* — Whether this is a recurring charge
  - **license_key** *(string)* — License key for the purchase
  - **license_id** *(string)* — Unique identifier of the license
  - **license_disabled** *(boolean)* — Whether the license has been disabled
  - **license_uses** *(number)* — Number of times the license key has been activated/verified
  - **affiliate** *(object | null)* — Affiliate details if the sale was referred
    - **email** *(string)* — Affiliate's email address
    - **amount** *(string)* — Formatted affiliate commission amount
  - **offer_code** *(object | null)* — Offer code used for the purchase
    - **code** *(string)* — Offer code string
    - **name** *(string)* — Offer code name (same as code)
    - **displayed_amount_off** *(string)* — Formatted discount amount (e.g. "50%")
  - **quantity** *(number)* — Number of units purchased

cURL example:

```
curl https://api.gumroad.com/v2/sales/FO8TXN-dvxYabdavG97Y-Q==/undo_revoke_access \
  -d "access_token=ACCESS_TOKEN" \
  -X PUT
```

Example response:

```
{
  "success": true,
  "sale": {
    "id": "FO8TXN-dvxYabdavG97Y-Q==",
    "email": "calvin@gumroad.com",
    "access_revoked": false
  }
}
```

### POST /sales/:id/resend_receipt

Resend the purchase receipt to the customer's email. Available with the 'edit_sales' scope.

```
https://api.gumroad.com/v2/sales/:id/resend_receipt
```

cURL example:

```
curl https://api.gumroad.com/v2/sales/A-m3CDDC5dlrSdKZp0RFhA==/resend_receipt \
  -d "access_token=ACCESS_TOKEN" \
  -X POST
```

Gumroad CLI:

```
gumroad sales resend-receipt A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true
}
```
