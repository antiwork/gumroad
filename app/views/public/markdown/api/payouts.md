# Gumroad API: Payouts

### GET /payouts

Retrieves all of the payouts for the authenticated user. Available with the 'view_payouts' scope.

```
https://api.gumroad.com/v2/payouts
```

#### Parameters:

- **after** (optional, date in form YYYY-MM-DD) - Only return payouts after this date
- **before** (optional, date in form YYYY-MM-DD) - Only return payouts before this date
- **page_key** (optional) - A key representing a page of results. It is given in the response as `next_page_key`.
- **include_upcoming** (optional, default: "true") - Set to "false" to exclude the upcoming payout from the response.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **next_page_url** *(string)* — URL for the next page of results
- **next_page_key** *(string)* — Key to pass as page_key for the next page
- **payouts** *(array)* — Array of payout objects
  - **id** *(string | null)* — Unique identifier for the payout (null for upcoming payouts)
  - **amount** *(string)* — Payout amount as a decimal string
  - **currency** *(string)* — ISO currency code (e.g. "USD")
  - **status** *(string)* — Payout status: "payable", "completed", "pending", or "failed"
  - **created_at** *(string)* — ISO 8601 timestamp of when the payout was created
  - **processed_at** *(string | null)* — ISO 8601 timestamp of when the payout was processed
  - **payment_processor** *(string)* — Payment processor used (e.g. "stripe", "paypal")
  - **bank_account_visual** *(string | null)* — Masked bank account number (present for Stripe payouts)
  - **paypal_email** *(string | null)* — PayPal email address (present for PayPal payouts)

cURL example:

```
curl https://api.gumroad.com/v2/payouts \
  -d "access_token=ACCESS_TOKEN" \
  -d "before=2021-09-03" \
  -d "after=2020-09-03" \
  -X GET
```

Gumroad CLI:

```
gumroad payouts list --before 2021-09-03 --after 2020-09-03
```

Example response:

```
{
  "success": true,
  "next_page_url": "/v2/payouts?page_key=20240709081040000000-fEGTaE&before=2021-09-03&after=2020-09-03",
  "next_page_key": "20240709081040000000-fEGTaE",
  "payouts": [
    {
      "id": null,
      "amount": "75.00",
      "currency": "USD",
      "status": "payable",
      "created_at": "2021-01-14T00:00:00Z",
      "processed_at": null,
      "payment_processor": "stripe",
      "bank_account_visual": "******1234",
      "paypal_email": null
    },
    {
      "id": "fEGTaEpuKDsnDvf_MfecTA==",
      "amount": "150.00",
      "currency": "USD",
      "status": "completed",
      "created_at": "2021-01-05T19:38:56Z",
      "processed_at": "2021-01-06T10:15:30Z",
      "payment_processor": "stripe",
      "bank_account_visual": "******1234",
      "paypal_email": null
    },
    {
      "id": "32-nPainqpLj1B_WIwVlMw==",
      "amount": "275.50",
      "currency": "USD",
      "status": "pending",
      "created_at": "2021-01-04T14:22:10Z",
      "processed_at": null,
      "payment_processor": "paypal",
      "bank_account_visual": null,
      "paypal_email": "test@example.com"
    },
    {
      "id": "GazW4_NBcQy-o7Gjjng7lw==",
      "amount": "89.99",
      "currency": "EUR",
      "status": "failed",
      "created_at": "2021-01-03T09:45:32Z",
      "processed_at": null,
      "payment_processor": "stripe",
      "bank_account_visual": "******1234",
      "paypal_email": null
    }
  ]
}
```

### GET /payouts/:id

Retrieves the details of a specific payout by this user. Available with the 'view_payouts' scope.

```
https://api.gumroad.com/v2/payouts/:id
```

#### Parameters:

- **include_sales** (optional, default: "true") - Set to "false" to exclude the "sales", "refunded_sales", and "disputed_sales" details from the response.
- **include_transactions** (optional, default: "false") - Set to "true" to include the same transaction details in the response as exported payout CSV. All balance-affecting transactions included in the payout will be listed in a "transactions" array. Each transaction will have these keys: { type:, date:, purchase_id:, item_name:, buyer_name:, buyer_email:, taxes:, shipping:, sale_price:, gumroad_fees:, net_total: }. The "type" of transactions can be "Sale", "Chargeback", "Full Refund", "Partial Refund", "PayPal Refund", "Stripe Connect Refund", "Affiliate Credit", "PayPal Connect Affiliate Fees", "Stripe Connect Affiliate Fees", "PayPal Payouts", "Stripe Connect Payouts", "Credit", "Payout Fee", and "Technical Adjustment".

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **payout** *(object)* — The payout object
  - **id** *(string | null)* — Unique identifier for the payout (null for upcoming payouts)
  - **amount** *(string)* — Payout amount as a decimal string
  - **currency** *(string)* — ISO currency code (e.g. "USD")
  - **status** *(string)* — Payout status: "payable", "completed", "pending", or "failed"
  - **created_at** *(string)* — ISO 8601 timestamp of when the payout was created
  - **processed_at** *(string | null)* — ISO 8601 timestamp of when the payout was processed
  - **payment_processor** *(string)* — Payment processor used (e.g. "stripe", "paypal")
  - **bank_account_visual** *(string | null)* — Masked bank account number (present for Stripe payouts)
  - **paypal_email** *(string | null)* — PayPal email address (present for PayPal payouts)
  - **sales** *(array)* — Array of sale IDs included in this payout (omitted if include_sales is "false")
  - **refunded_sales** *(array)* — Array of refunded sale IDs in this payout (omitted if include_sales is "false")
  - **disputed_sales** *(array)* — Array of disputed sale IDs in this payout (omitted if include_sales is "false")
  - **transactions** *(array)* — Detailed transaction list matching payout CSV export (present when include_transactions is "true")
    - **type** *(string)* — Transaction type (e.g. "Sale", "Chargeback", "Full Refund", "Partial Refund", "Affiliate Credit", "Payout Fee", etc.)
    - **date** *(string)* — Transaction date (YYYY-MM-DD)
    - **purchase_id** *(string)* — Associated purchase ID
    - **item_name** *(string)* — Name of the purchased item
    - **buyer_name** *(string)* — Name of the buyer
    - **buyer_email** *(string)* — Email of the buyer
    - **taxes** *(number | string)* — Tax amount
    - **shipping** *(number | string)* — Shipping amount
    - **sale_price** *(number)* — Sale price (negative for refunds/chargebacks)
    - **gumroad_fees** *(number | string)* — Gumroad fees
    - **net_total** *(number)* — Net total after fees (negative for refunds/chargebacks)

cURL example:

```
curl https://api.gumroad.com/v2/payouts/fEGTaEpuKDsnDvf_MfecTA== \
  -d "access_token=ACCESS_TOKEN" \
  -d "include_transactions=true" \
  -X GET
```

Gumroad CLI:

```
gumroad payouts view fEGTaEpuKDsnDvf_MfecTA==
```

Example response:

```
{
  "success": true,
  "payout": {
    "id": "fEGTaEpuKDsnDvf_MfecTA==",
    "amount": "150.00",
    "currency": "USD",
    "status": "completed",
    "created_at": "2021-01-15T19:38:56Z",
    "processed_at": "2021-01-16T10:15:30Z",
    "payment_processor": "stripe",
    "sales": ["A-m3CDDC5dlrSdKZp0RFhA==", "mN7CdHiwHaR9FlxKvF-n-g=="],
    "refunded_sales": ["mN7CdHiwHaR9FlxKvF-n-g=="],
    "disputed_sales": ["A-m3CDDC5dlrSdKZp0RFhA=="],
    "transactions": [
      {
        "type": "Sale",
        "date": "2021-01-04",
        "purchase_id": "A-m3CDDC5dlrSdKZp0RFhA==",
        "item_name": "Beautiful widget",
        "buyer_name": "Jane Doe",
        "buyer_email": "jane@example.com",
        "taxes": 0.0,
        "shipping": 0.0,
        "sale_price": 200.0,
        "gumroad_fees": 26.6,
        "net_total": 173.4
      },
      {
        "type": "Sale",
        "date": "2021-01-05",
        "purchase_id": "mN7CdHiwHaR9FlxKvF-n-g==",
        "item_name": "Demo",
        "buyer_name": "John Doe",
        "buyer_email": "john@example.com",
        "taxes": 0.0,
        "shipping": 0.0,
        "sale_price": 10.0,
        "gumroad_fees": 2.09,
        "net_total": 7.91
      },
      {
        "type": "Full Refund",
        "date": "2021-01-05",
        "purchase_id": "mN7CdHiwHaR9FlxKvF-n-g==",
        "item_name": "Demo",
        "buyer_name": "John Doe",
        "buyer_email": "john@example.com",
        "taxes": 0.0,
        "shipping": 0.0,
        "sale_price": -10,
        "gumroad_fees": 2.09,
        "net_total": -7.91
      },
      {
        "type": "Chargeback",
        "date": "2021-01-05",
        "purchase_id": "A-m3CDDC5dlrSdKZp0RFhA==",
        "item_name": "Beautiful widget",
        "buyer_name": "Jane Doe",
        "buyer_email": "jane@example.com",
        "taxes": 0.0,
        "shipping": 0.0,
        "sale_price": -200.0,
        "gumroad_fees": 26.6,
        "net_total": -173.4
      },
      {
        "type": "PayPal Payouts",
        "date": "2021-01-06",
        "purchase_id": "",
        "item_name": "",
        "buyer_name": "",
        "buyer_email": "",
        "taxes": "",
        "shipping": "",
        "sale_price": -667.0,
        "gumroad_fees": "",
        "net_total": -667.0
      },
      ...
    ]
  }
}
```

### GET /payouts/upcoming

Retrieves the details of upcoming payouts for this user. There can be up to 2 upcoming payouts at any given time. Available with the 'view_payouts' scope.

```
https://api.gumroad.com/v2/payouts/upcoming
```

#### Parameters:

- **include_sales** (optional, default: "true") - Set to "false" to exclude the "sales", "refunded_sales", and "disputed_sales" details from the response.
- **include_transactions** (optional, default: "false") - Set to "true" to include the same transaction details in the response as exported payout CSV. All balance-affecting transactions included in the payout will be listed in a "transactions" array. Each transaction will have these keys: { type:, date:, purchase_id:, item_name:, buyer_name:, buyer_email:, taxes:, shipping:, sale_price:, gumroad_fees:, net_total: }. The "type" of transactions can be "Sale", "Chargeback", "Full Refund", "Partial Refund", "PayPal Refund", "Stripe Connect Refund", "Affiliate Credit", "PayPal Connect Affiliate Fees", "Stripe Connect Affiliate Fees", "PayPal Payouts", "Stripe Connect Payouts", "Credit", "Payout Fee", and "Technical Adjustment".

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **payouts** *(array)* — Array of payout objects
  - **id** *(string | null)* — Unique identifier for the payout (null for upcoming payouts)
  - **amount** *(string)* — Payout amount as a decimal string
  - **currency** *(string)* — ISO currency code (e.g. "USD")
  - **status** *(string)* — Payout status: "payable", "completed", "pending", or "failed"
  - **created_at** *(string)* — ISO 8601 timestamp of when the payout was created
  - **processed_at** *(string | null)* — ISO 8601 timestamp of when the payout was processed
  - **payment_processor** *(string)* — Payment processor used (e.g. "stripe", "paypal")
  - **bank_account_visual** *(string | null)* — Masked bank account number (present for Stripe payouts)
  - **paypal_email** *(string | null)* — PayPal email address (present for PayPal payouts)
  - **sales** *(array)* — Array of sale IDs included in this payout (omitted if include_sales is "false")
  - **refunded_sales** *(array)* — Array of refunded sale IDs in this payout (omitted if include_sales is "false")
  - **disputed_sales** *(array)* — Array of disputed sale IDs in this payout (omitted if include_sales is "false")
  - **transactions** *(array)* — Detailed transaction list matching payout CSV export (present when include_transactions is "true")
    - **type** *(string)* — Transaction type (e.g. "Sale", "Chargeback", "Full Refund", "Partial Refund", "Affiliate Credit", "Payout Fee", etc.)
    - **date** *(string)* — Transaction date (YYYY-MM-DD)
    - **purchase_id** *(string)* — Associated purchase ID
    - **item_name** *(string)* — Name of the purchased item
    - **buyer_name** *(string)* — Name of the buyer
    - **buyer_email** *(string)* — Email of the buyer
    - **taxes** *(number | string)* — Tax amount
    - **shipping** *(number | string)* — Shipping amount
    - **sale_price** *(number)* — Sale price (negative for refunds/chargebacks)
    - **gumroad_fees** *(number | string)* — Gumroad fees
    - **net_total** *(number)* — Net total after fees (negative for refunds/chargebacks)

cURL example:

```
curl https://api.gumroad.com/v2/payouts/upcoming \
  -d "access_token=ACCESS_TOKEN" \
  -d "include_transactions=true" \
  -X GET
```

Gumroad CLI:

```
gumroad payouts upcoming
```

Example response:

```
{
  "success": true,
  "payouts": [
    {
      "id": null,
      "amount": "150.00",
      "currency": "USD",
      "status": "payable",
      "created_at": "2021-01-15T19:38:56Z",
      "processed_at": null,
      "payment_processor": "stripe",
      "sales": ["A-m3CDDC5dlrSdKZp0RFhA==", "mN7CdHiwHaR9FlxKvF-n-g=="],
      "refunded_sales": ["mN7CdHiwHaR9FlxKvF-n-g=="],
      "disputed_sales": ["A-m3CDDC5dlrSdKZp0RFhA=="],
      "transactions": [
        {
          "type": "Sale",
          "date": "2021-01-04",
          "purchase_id": "A-m3CDDC5dlrSdKZp0RFhA==",
          "item_name": "Beautiful widget",
          "buyer_name": "Jane Doe",
          "buyer_email": "jane@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": 200.0,
          "gumroad_fees": 26.6,
          "net_total": 173.4
        },
        {
          "type": "Sale",
          "date": "2021-01-05",
          "purchase_id": "mN7CdHiwHaR9FlxKvF-n-g==",
          "item_name": "Demo",
          "buyer_name": "John Doe",
          "buyer_email": "john@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": 10.0,
          "gumroad_fees": 2.09,
          "net_total": 7.91
        },
        {
          "type": "Full Refund",
          "date": "2021-01-05",
          "purchase_id": "mN7CdHiwHaR9FlxKvF-n-g==",
          "item_name": "Demo",
          "buyer_name": "John Doe",
          "buyer_email": "john@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": -10,
          "gumroad_fees": 2.09,
          "net_total": -7.91
        },
        {
          "type": "Chargeback",
          "date": "2021-01-05",
          "purchase_id": "A-m3CDDC5dlrSdKZp0RFhA==",
          "item_name": "Beautiful widget",
          "buyer_name": "Jane Doe",
          "buyer_email": "jane@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": -200.0,
          "gumroad_fees": 26.6,
          "net_total": -173.4
        },
        {
          "type": "PayPal Payouts",
          "date": "2021-01-06",
          "purchase_id": "",
          "item_name": "",
          "buyer_name": "",
          "buyer_email": "",
          "taxes": "",
          "shipping": "",
          "sale_price": -667.0,
          "gumroad_fees": "",
          "net_total": -667.0
        },
        ...
      ]
    }, {
      "id": null,
      "amount": "275.50",
      "currency": "USD",
      "status": "payable",
      "created_at": "2021-01-22T19:38:56Z",
      "processed_at": null,
      "payment_processor": "stripe",
      "sales": ["A-m3CDDC5dlrSdKZp0RFhA==", "mN7CdHiwHaR9FlxKvF-n-g=="],
      "refunded_sales": ["mN7CdHiwHaR9FlxKvF-n-g=="],
      "disputed_sales": ["A-m3CDDC5dlrSdKZp0RFhA=="],
      "transactions": [
        {
          "type": "Sale",
          "date": "2021-01-04",
          "purchase_id": "A-m3CDDC5dlrSdKZp0RFhA==",
          "item_name": "Beautiful widget",
          "buyer_name": "Jane Doe",
          "buyer_email": "jane@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": 200.0,
          "gumroad_fees": 26.6,
          "net_total": 173.4
        },
        {
          "type": "Sale",
          "date": "2021-01-05",
          "purchase_id": "mN7CdHiwHaR9FlxKvF-n-g==",
          "item_name": "Demo",
          "buyer_name": "John Doe",
          "buyer_email": "john@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": 10.0,
          "gumroad_fees": 2.09,
          "net_total": 7.91
        },
        {
          "type": "Full Refund",
          "date": "2021-01-05",
          "purchase_id": "mN7CdHiwHaR9FlxKvF-n-g==",
          "item_name": "Demo",
          "buyer_name": "John Doe",
          "buyer_email": "john@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": -10,
          "gumroad_fees": 2.09,
          "net_total": -7.91
        },
        {
          "type": "Chargeback",
          "date": "2021-01-05",
          "purchase_id": "A-m3CDDC5dlrSdKZp0RFhA==",
          "item_name": "Beautiful widget",
          "buyer_name": "Jane Doe",
          "buyer_email": "jane@example.com",
          "taxes": 0.0,
          "shipping": 0.0,
          "sale_price": -200.0,
          "gumroad_fees": 26.6,
          "net_total": -173.4
        },
        {
          "type": "PayPal Payouts",
          "date": "2021-01-06",
          "purchase_id": "",
          "item_name": "",
          "buyer_name": "",
          "buyer_email": "",
          "taxes": "",
          "shipping": "",
          "sale_price": -667.0,
          "gumroad_fees": "",
          "net_total": -667.0
        },
        ...
      ]
    }
  ]
}
```
