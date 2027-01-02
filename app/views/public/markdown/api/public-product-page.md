# Gumroad API: Public product page

### GET /l/:permalink.json

Retrieve the public, display data for a product page — no authentication required. This is the read/display counterpart to the OAuth Products API: it returns exactly the information shown on the rendered product page (price, covers, description, reviews, variants, and social proof), and never exposes buyer-specific, seller-private, or analytics fields. Append `.json` to any public product URL.

```
https://[seller].gumroad.com/l/:permalink.json
```

#### Response fields

- **api_version** *(number)* — The schema version of this public payload
- **id** *(string)* — The product's unique external ID
- **permalink** *(string)* — The product's permalink
- **name** *(string)* — The product's name
- **native_type** *(string)* — The product type (e.g. digital, membership, bundle)
- **url** *(string)* — The full public product URL
- **thumbnail_url** *(string)* — The product's thumbnail image URL, if set
- **created_at** *(string)* — ISO 8601 creation timestamp
- **updated_at** *(string)* — ISO 8601 last-updated timestamp
- **seller** *(object)* — Public author byline (name, avatar, profile URL, verified) — no PII
- **price_cents** *(number)* — The product's price in cents
- **currency_code** *(string)* — The product's currency code
- **price_formatted** *(string)* — The human-formatted price
- **display_price** *(object)* — What this visitor would see on the product page: discount applied and converted to the visitor's currency (from their IP, or ?currency=) when checkout can charge in it. Keys: price, price_cents, currency_code, localized, plus original_price and original_price_cents when discounted, and options for products with variants. Checkout adds tax from the buyer's billing country. When the seller includes tax in their prices, buyers outside the US and Canada pay this price and no tax is added. Call it from the visitor's browser: a server-side call returns your server's currency. Responses are never cached.
- **is_pay_what_you_want** *(boolean)* — Whether the buyer can name their price
- **suggested_price_cents** *(number)* — Suggested price for pay-what-you-want products; otherwise null
- **is_recurring_billing** *(boolean)* — Whether the product is a subscription
- **is_tiered_membership** *(boolean)* — Whether the product is a tiered membership
- **recurrences** *(object)* — Available subscription durations and pricing; null for non-recurring products
- **free_trial** *(object)* — Free trial duration, if enabled; otherwise null
- **description_html** *(string)* — The product's rich-text description as HTML
- **summary** *(string)* — The product's short custom summary, if set
- **covers** *(array)* — All product preview images/media
- **attributes** *(array)* — Public name/value product attributes
- **ratings** *(object)* — Average rating, review count, and a five-item percentages array ordered from 1 star through 5 stars; null when the creator hides reviews
- **reviews** *(array)* — Up to five of the reviews the product page shows (id, rating, message, rater name/avatar, created_at, seller response), best-rated first; null when the creator hides reviews. Never includes purchase or buyer identifiers
- **sales_count** *(number)* — Number of sales; null unless the creator opts to show the sales count
- **options** *(array)* — Variants/tiers with per-option pricing and inventory
- **quantity_remaining** *(number)* — Remaining inventory, if the product is limited
- **is_quantity_enabled** *(boolean)* — Whether buyers can choose a quantity
- **is_sales_limited** *(boolean)* — Whether the product has a max purchase count
- **is_published** *(boolean)* — Whether the product is published and live
- **is_physical** *(boolean)* — Whether the product is physical
- **refund_policy** *(object)* — The applicable refund policy, if any

cURL example:

```
curl https://sahil.gumroad.com/l/pencil.json \
  -X GET
```

Example response:

```
{
  "api_version": 1,
  "id": "A-m3CDDC5dlrSdKZp0RFhA==",
  "permalink": "pencil",
  "name": "Pencil Icon PSD",
  "native_type": "digital",
  "url": "https://sahil.gumroad.com/l/pencil",
  "thumbnail_url": "https://public-files.gumroad.com/variants/abc/def",
  "created_at": "2024-01-01T00:00:00Z",
  "updated_at": "2024-02-01T00:00:00Z",
  "seller": {
    "id": "G_-mnBf9b1j9A7a4ub4nFQ==",
    "name": "Sahil",
    "avatar_url": "https://public-files.gumroad.com/user/abc/avatar",
    "profile_url": "https://sahil.gumroad.com",
    "is_verified": true
  },
  "price_cents": 100,
  "currency_code": "usd",
  "price_formatted": "$1",
  "is_pay_what_you_want": false,
  "suggested_price_cents": null,
  "is_recurring_billing": false,
  "is_tiered_membership": false,
  "recurrences": null,
  "free_trial": null,
  "description_html": "<p>I made this for fun.</p>",
  "summary": "You'll get one PSD file.",
  "covers": [],
  "attributes": [{ "name": "Format", "value": "PSD" }],
  "ratings": { "count": 12, "average": 4.5, "percentages": [0, 0, 8, 34, 58] },
  "reviews": [
    {
      "id": "rev_abc123",
      "rating": 5,
      "message": "Exactly what I needed.",
      "rater": { "name": "Alex", "avatar_url": "https://public-files.gumroad.com/user/xyz/avatar" },
      "created_at": "2024-01-15T12:00:00Z",
      "response": { "message": "Thanks Alex!" }
    }
  ],
  "sales_count": null,
  "options": [],
  "quantity_remaining": null,
  "is_quantity_enabled": false,
  "is_sales_limited": false,
  "is_published": true,
  "is_physical": false,
  "refund_policy": { "title": "30-day money back guarantee", "fine_print": null, "updated_at": "2024-01-01" }
}
```
