# Gumroad API: Licenses

### POST /licenses/verify

Verify a license

```
https://api.gumroad.com/v2/licenses/verify
```

#### Parameters:

- **product_id** (the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)
- **license_key** (the license key provided by your customer)
- **increment_uses_count** ("true"/"false", optional, default: "true")

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **uses** *(number)* — Current number of times this license has been used
- **purchase** *(object)* — The purchase associated with this license
  - **seller_id** *(string)* — Unique identifier of the seller
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **permalink** *(string)* — Short permalink slug
  - **product_permalink** *(string)* — Full product URL
  - **email** *(string)* — Email address of the buyer
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **tax_cents** *(number)* — Tax amount in cents
  - **tax_included_in_price** *(boolean)* — Whether tax was included in the sale price (omitted when the purchase was not taxable)
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **currency** *(string)* — ISO currency code
  - **quantity** *(number)* — Number of units purchased
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number
    - **type** *(string | null)* — Card type (e.g. "visa")
  - **order_number** *(number)* — Numeric order identifier
  - **sale_id** *(string)* — Unique identifier of the sale
  - **sale_timestamp** *(string)* — ISO 8601 timestamp of the sale
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **variants** *(string)* — Formatted string of selected variants
  - **license_key** *(string)* — License key for the purchase
  - **is_multiseat_license** *(boolean)* — Whether this is a multi-seat license
  - **ip_country** *(string)* — Country name based on buyer's IP address
  - **recurrence** *(string | null)* — Subscription billing interval if applicable
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **gift_price_including_listed_tax_cents** *(number)* — The gifter's price plus any tax that was inside the listed price, in cents (present on a gift recipient's purchase)
  - **refunded** *(boolean)* — Whether the purchase has been refunded
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **id** *(string)* — Unique identifier for the purchase
  - **created_at** *(string)* — ISO 8601 timestamp of when the purchase was created
  - **custom_fields** *(array)* — Custom fields from the purchase
  - **chargebacked** *(boolean)* — Whether the purchase was charged back (non-subscription product only)
  - **subscription_ended_at** *(string | null)* — Timestamp when the subscription ended (subscription product only)
  - **subscription_cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled (subscription product only)
  - **subscription_failed_at** *(string | null)* — Timestamp of the last failed charge (subscription product only)

cURL example:

```
curl https://api.gumroad.com/v2/licenses/verify \
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \
  -X POST
```

Gumroad CLI:

```
echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses verify \
  --product 32-nPAicqbLj8B_WswVlMw==
```

Example response:

```
{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}
```

### PUT /licenses/enable

Enable a license

```
https://api.gumroad.com/v2/licenses/enable
```

#### Parameters:

- **product_id** (the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)
- **license_key** (the license key provided by your customer)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **uses** *(number)* — Current number of times this license has been used
- **purchase** *(object)* — The purchase associated with this license
  - **seller_id** *(string)* — Unique identifier of the seller
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **permalink** *(string)* — Short permalink slug
  - **product_permalink** *(string)* — Full product URL
  - **email** *(string)* — Email address of the buyer
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **tax_cents** *(number)* — Tax amount in cents
  - **tax_included_in_price** *(boolean)* — Whether tax was included in the sale price (omitted when the purchase was not taxable)
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **currency** *(string)* — ISO currency code
  - **quantity** *(number)* — Number of units purchased
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number
    - **type** *(string | null)* — Card type (e.g. "visa")
  - **order_number** *(number)* — Numeric order identifier
  - **sale_id** *(string)* — Unique identifier of the sale
  - **sale_timestamp** *(string)* — ISO 8601 timestamp of the sale
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **variants** *(string)* — Formatted string of selected variants
  - **license_key** *(string)* — License key for the purchase
  - **is_multiseat_license** *(boolean)* — Whether this is a multi-seat license
  - **ip_country** *(string)* — Country name based on buyer's IP address
  - **recurrence** *(string | null)* — Subscription billing interval if applicable
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **gift_price_including_listed_tax_cents** *(number)* — The gifter's price plus any tax that was inside the listed price, in cents (present on a gift recipient's purchase)
  - **refunded** *(boolean)* — Whether the purchase has been refunded
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **id** *(string)* — Unique identifier for the purchase
  - **created_at** *(string)* — ISO 8601 timestamp of when the purchase was created
  - **custom_fields** *(array)* — Custom fields from the purchase
  - **chargebacked** *(boolean)* — Whether the purchase was charged back (non-subscription product only)
  - **subscription_ended_at** *(string | null)* — Timestamp when the subscription ended (subscription product only)
  - **subscription_cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled (subscription product only)
  - **subscription_failed_at** *(string | null)* — Timestamp of the last failed charge (subscription product only)

cURL example:

```
curl https://api.gumroad.com/v2/licenses/enable \
  -d "access_token=ACCESS_TOKEN" \
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \
  -X PUT
```

Gumroad CLI:

```
echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses enable \
  --product 32-nPAicqbLj8B_WswVlMw==
```

Example response:

```
{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}
```

### PUT /licenses/disable

Disable a license

```
https://api.gumroad.com/v2/licenses/disable
```

#### Parameters:

- **product_id** (the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)
- **license_key** (the license key provided by your customer)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **uses** *(number)* — Current number of times this license has been used
- **purchase** *(object)* — The purchase associated with this license
  - **seller_id** *(string)* — Unique identifier of the seller
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **permalink** *(string)* — Short permalink slug
  - **product_permalink** *(string)* — Full product URL
  - **email** *(string)* — Email address of the buyer
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **tax_cents** *(number)* — Tax amount in cents
  - **tax_included_in_price** *(boolean)* — Whether tax was included in the sale price (omitted when the purchase was not taxable)
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **currency** *(string)* — ISO currency code
  - **quantity** *(number)* — Number of units purchased
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number
    - **type** *(string | null)* — Card type (e.g. "visa")
  - **order_number** *(number)* — Numeric order identifier
  - **sale_id** *(string)* — Unique identifier of the sale
  - **sale_timestamp** *(string)* — ISO 8601 timestamp of the sale
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **variants** *(string)* — Formatted string of selected variants
  - **license_key** *(string)* — License key for the purchase
  - **is_multiseat_license** *(boolean)* — Whether this is a multi-seat license
  - **ip_country** *(string)* — Country name based on buyer's IP address
  - **recurrence** *(string | null)* — Subscription billing interval if applicable
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **gift_price_including_listed_tax_cents** *(number)* — The gifter's price plus any tax that was inside the listed price, in cents (present on a gift recipient's purchase)
  - **refunded** *(boolean)* — Whether the purchase has been refunded
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **id** *(string)* — Unique identifier for the purchase
  - **created_at** *(string)* — ISO 8601 timestamp of when the purchase was created
  - **custom_fields** *(array)* — Custom fields from the purchase
  - **chargebacked** *(boolean)* — Whether the purchase was charged back (non-subscription product only)
  - **subscription_ended_at** *(string | null)* — Timestamp when the subscription ended (subscription product only)
  - **subscription_cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled (subscription product only)
  - **subscription_failed_at** *(string | null)* — Timestamp of the last failed charge (subscription product only)

cURL example:

```
curl https://api.gumroad.com/v2/licenses/disable \
  -d "access_token=ACCESS_TOKEN" \
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \
  -X PUT
```

Gumroad CLI:

```
echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses disable \
  --product 32-nPAicqbLj8B_WswVlMw==
```

Example response:

```
{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}
```

### PUT /licenses/decrement_uses_count

Decrement the uses count of a license

```
https://api.gumroad.com/v2/licenses/decrement_uses_count
```

#### Parameters:

- **product_id** (the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)
- **license_key** (the license key provided by your customer)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **uses** *(number)* — Current number of times this license has been used
- **purchase** *(object)* — The purchase associated with this license
  - **seller_id** *(string)* — Unique identifier of the seller
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **permalink** *(string)* — Short permalink slug
  - **product_permalink** *(string)* — Full product URL
  - **email** *(string)* — Email address of the buyer
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **tax_cents** *(number)* — Tax amount in cents
  - **tax_included_in_price** *(boolean)* — Whether tax was included in the sale price (omitted when the purchase was not taxable)
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **currency** *(string)* — ISO currency code
  - **quantity** *(number)* — Number of units purchased
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number
    - **type** *(string | null)* — Card type (e.g. "visa")
  - **order_number** *(number)* — Numeric order identifier
  - **sale_id** *(string)* — Unique identifier of the sale
  - **sale_timestamp** *(string)* — ISO 8601 timestamp of the sale
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **variants** *(string)* — Formatted string of selected variants
  - **license_key** *(string)* — License key for the purchase
  - **is_multiseat_license** *(boolean)* — Whether this is a multi-seat license
  - **ip_country** *(string)* — Country name based on buyer's IP address
  - **recurrence** *(string | null)* — Subscription billing interval if applicable
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **gift_price_including_listed_tax_cents** *(number)* — The gifter's price plus any tax that was inside the listed price, in cents (present on a gift recipient's purchase)
  - **refunded** *(boolean)* — Whether the purchase has been refunded
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **id** *(string)* — Unique identifier for the purchase
  - **created_at** *(string)* — ISO 8601 timestamp of when the purchase was created
  - **custom_fields** *(array)* — Custom fields from the purchase
  - **chargebacked** *(boolean)* — Whether the purchase was charged back (non-subscription product only)
  - **subscription_ended_at** *(string | null)* — Timestamp when the subscription ended (subscription product only)
  - **subscription_cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled (subscription product only)
  - **subscription_failed_at** *(string | null)* — Timestamp of the last failed charge (subscription product only)

cURL example:

```
curl https://api.gumroad.com/v2/licenses/decrement_uses_count \
  -d "access_token=ACCESS_TOKEN" \
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \
  -X PUT
```

Gumroad CLI:

```
echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses decrement \
  --product 32-nPAicqbLj8B_WswVlMw==
```

Example response:

```
{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}
```

### PUT /licenses/rotate

Rotate a license key. The old license key will no longer be valid.

```
https://api.gumroad.com/v2/licenses/rotate
```

#### Parameters:

- **product_id** (the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)
- **license_key** (the license key provided by your customer)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **uses** *(number)* — Current number of times this license has been used
- **purchase** *(object)* — The purchase associated with this license
  - **seller_id** *(string)* — Unique identifier of the seller
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **permalink** *(string)* — Short permalink slug
  - **product_permalink** *(string)* — Full product URL
  - **email** *(string)* — Email address of the buyer
  - **price** *(number)* — Price paid in cents, without the tax Gumroad collects. To check that a buyer paid the listed price, compare price_including_listed_tax_cents, not price
  - **price_including_listed_tax_cents** *(number)* — Price plus any tax that was inside the listed price, in USD cents. Still counts that tax if a business gave a valid tax ID and was not charged it. Equal to price when tax was added on top
  - **tax_cents** *(number)* — Tax amount in cents
  - **tax_included_in_price** *(boolean)* — Whether tax was included in the sale price (omitted when the purchase was not taxable)
  - **gumroad_fee** *(number)* — Gumroad fee in cents
  - **currency** *(string)* — ISO currency code
  - **quantity** *(number)* — Number of units purchased
  - **discover_fee_charged** *(boolean)* — Whether a Gumroad Discover fee was charged
  - **can_contact** *(boolean)* — Whether the seller can contact the buyer
  - **referrer** *(string)* — Referrer URL or "direct"
  - **card** *(object)* — Payment card details
    - **visual** *(string | null)* — Masked card number
    - **type** *(string | null)* — Card type (e.g. "visa")
  - **order_number** *(number)* — Numeric order identifier
  - **sale_id** *(string)* — Unique identifier of the sale
  - **sale_timestamp** *(string)* — ISO 8601 timestamp of the sale
  - **purchaser_id** *(string)* — Unique identifier of the purchaser
  - **subscription_id** *(string | null)* — Subscription identifier if applicable
  - **variants** *(string)* — Formatted string of selected variants
  - **license_key** *(string)* — License key for the purchase
  - **is_multiseat_license** *(boolean)* — Whether this is a multi-seat license
  - **ip_country** *(string)* — Country name based on buyer's IP address
  - **recurrence** *(string | null)* — Subscription billing interval if applicable
  - **is_gift_receiver_purchase** *(boolean)* — Whether this purchase was received as a gift
  - **gift_price_including_listed_tax_cents** *(number)* — The gifter's price plus any tax that was inside the listed price, in cents (present on a gift recipient's purchase)
  - **refunded** *(boolean)* — Whether the purchase has been refunded
  - **disputed** *(boolean)* — Whether a dispute has been filed
  - **dispute_won** *(boolean)* — Whether the dispute was won by the seller
  - **id** *(string)* — Unique identifier for the purchase
  - **created_at** *(string)* — ISO 8601 timestamp of when the purchase was created
  - **custom_fields** *(array)* — Custom fields from the purchase
  - **chargebacked** *(boolean)* — Whether the purchase was charged back (non-subscription product only)
  - **subscription_ended_at** *(string | null)* — Timestamp when the subscription ended (subscription product only)
  - **subscription_cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled (subscription product only)
  - **subscription_failed_at** *(string | null)* — Timestamp of the last failed charge (subscription product only)

cURL example:

```
curl https://api.gumroad.com/v2/licenses/rotate \
  -d "access_token=ACCESS_TOKEN" \
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \
  -X PUT
```

Gumroad CLI:

```
echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses rotate \
  --product 32-nPAicqbLj8B_WswVlMw==
```

Example response:

```
{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}
```
