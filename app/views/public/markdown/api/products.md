# Gumroad API: Products

### GET /products

Retrieve all of the existing products for the authenticated user.

```
https://api.gumroad.com/v2/products
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **products** *(array)* — Array of product objects
  - **custom_permalink** *(string | null)* — Custom URL slug for the product
  - **custom_receipt** *(string | null)* — Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead
  - **custom_receipt_text** *(string | null)* — Message shown on the buyer's receipt
  - **custom_view_content_button_text** *(string | null)* — Text on the receipt's button that opens the product
  - **custom_summary** *(string | null)* — Custom summary shown to buyers
  - **custom_html** *(string | null)* — Custom landing page HTML for the product
  - **custom_fields** *(array)* — Combined list of the seller's global checkout custom fields and the product's own custom fields
  - **additional_details** *(array)* — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out
  - **customizable_price** *(boolean | null)* — Whether pay-what-you-want pricing is enabled
  - **description** *(string | null)* — Product description
  - **deleted** *(boolean)* — Whether the product has been deleted
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed
  - **name** *(string)* — Product name
  - **preview_url** *(string | null)* — URL of the product preview
  - **require_shipping** *(boolean)* — Whether shipping info is required
  - **subscription_duration** *(string | null)* — Subscription billing interval
  - **published** *(boolean)* — Whether the product is published
  - **url** *(null)* — Deprecated, always null
  - **id** *(string)* — Unique identifier for the product
  - **price** *(number)* — Price in cents
  - **purchasing_power_parity_prices** *(object)* — Country-code-keyed prices adjusted for purchasing power parity (present when the seller has purchasing power parity enabled and the product has not opted out)
  - **currency** *(string)* — ISO currency code (e.g. "usd")
  - **taxonomy_id** *(number | null)* — Numeric category ID
  - **category** *(string | null)* — Full category path
  - **category_label** *(string | null)* — Human-readable category label
  - **short_url** *(string)* — Short Gumroad URL for the product
  - **thumbnail_url** *(string | null)* — URL of the product thumbnail image
  - **covers** *(array)* — Covers for the product, in display order
    - **id** *(string)* — Unique identifier for the cover
    - **url** *(string)* — Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)
    - **original_url** *(string)* — URL of the original uploaded asset
    - **thumbnail** *(string | null)* — Thumbnail URL for oEmbed covers; null otherwise
    - **type** *(string)* — One of "image", "video", "oembed", or "unsplash"
    - **filetype** *(string | null)* — File extension; null when no file is attached
    - **width** *(number)* — Display width in pixels
    - **height** *(number)* — Display height in pixels
    - **native_width** *(number)* — Intrinsic width of the source asset in pixels
    - **native_height** *(number)* — Intrinsic height of the source asset in pixels
  - **main_cover_id** *(string | null)* — ID of the first cover in display order; null when the product has no covers
  - **tags** *(array)* — Tags associated with the product
  - **formatted_price** *(string)* — Human-readable formatted price
  - **file_info** *(object)* — Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).
  - **bundle_products** *(array)* — Items contained in a bundle product; empty for non-bundle products
    - **product_id** *(string)* — External ID of the included product
    - **variant_id** *(string | null)* — External ID of the selected variant, if any
    - **quantity** *(number)* — Quantity of this item in the bundle
    - **position** *(number)* — Order of this item within the bundle
  - **sales_count** *(number)* — Total number of sales (available with the 'view_sales' or 'account' scope)
  - **sales_usd_cents** *(number)* — Total revenue in USD cents (available with the 'view_sales' or 'account' scope)
  - **is_tiered_membership** *(boolean)* — Whether this is a tiered membership product
  - **recurrences** *(array | null)* — Available subscription durations (present when is_tiered_membership is true; otherwise null)
  - **is_preorder** *(boolean)* — Whether the product is a preorder (present only for preorder products)
  - **is_in_preorder_state** *(boolean)* — Whether the preorder has not yet been released (present only for preorder products)
  - **release_at** *(string)* — Preorder release timestamp (present only for preorder products)
  - **custom_delivery_url** *(null)* — Deprecated, always null (present only with the 'view_sales' or 'account' scope)
  - **variants** *(array)* — Variant categories and their options
    - **title** *(string)* — Variant category title (e.g. "Tier")
    - **options** *(array)* — Options within this variant category
      - **name** *(string)* — Option name
      - **price_difference** *(number | null)* — Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)
      - **purchasing_power_parity_prices** *(object | null)* — PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **is_pay_what_you_want** *(boolean)* — Whether this option is pay-what-you-want
      - **url** *(null)* — Deprecated, always null
      - **recurrence_prices** *(object | null)* — Prices per recurrence interval (present for membership products; otherwise null)
        - **price_cents** *(number)* — Price in cents for this recurrence
        - **suggested_price_cents** *(number | null)* — Suggested price in cents (may return a number if is_pay_what_you_want is true)
        - **purchasing_power_parity_prices** *(object)* — PPP-adjusted prices for this recurrence (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **rich_content** *(array)* — Per-variant rich content pages (omitted from GET /v2/products list responses)
- **next_page_key** *(string)* — Opaque cursor to pass as page_key to fetch the next page (present when more results follow)
- **next_page_url** *(string)* — Path-relative URL (with query string) for the next page of results (present when more results follow)

cURL example:

```
curl https://api.gumroad.com/v2/products \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad products list
```

Example response:

```
{
  "success": true,
  "products": [{
    "custom_permalink": null,
    "custom_receipt": null, # Deprecated, use custom_receipt_text
    "custom_receipt_text": "Thanks for your order!",
    "custom_view_content_button_text": "Open it",
    "custom_summary": "You'll get one PSD file.",
    "custom_fields": [],
    "additional_details": [{ "name": "Format", "value": "PSD" }, { "name": "Pages", "value": "12" }],
    "customizable_price": null,
    "description": "I made this for fun.",
    "deleted": false,
    "max_purchase_count": null,
    "name": "Pencil Icon PSD",
    "preview_url": null,
    "require_shipping": false,
    "subscription_duration": null,
    "published": true,
    "url": null, # Deprecated, always null
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "price": 100,
    "taxonomy_id": 123,
    "category": "design/ui-and-web/figma",
    "category_label": "Figma",
    "purchasing_power_parity_prices": {
      "US": 100,
      "IN": 50,
      "EC": 25
    },
    "currency": "usd",
    "short_url": "https://sahil.gumroad.com/l/pencil",
    "thumbnail_url": "https://public-files.gumroad.com/variants/72iaezqqthnj1350mdc618namqki/f2f9c6fc18a80b8bafa38f3562360c0e42507f1c0052dcb708593f7efa3bdab8",
    "tags": ["pencil", "icon"],
    "formatted_price": "$1",
    "file_info": {},
    "sales_count": 0, # available with the 'view_sales' or 'account' scope
    "sales_usd_cents": 0, # available with the 'view_sales' or 'account' scope
    "is_tiered_membership": true,
    "recurrences": ["monthly"], # if is_tiered_membership is true, renders list of available subscription durations; otherwise null
    "variants": [
      {
        "title": "Tier",
        "options": [
          {
            "name": "First Tier",
            "price_difference": 0, # 0 for tiered membership options; non-zero for non-membership options with a price bump
            "purchasing_power_parity_prices": { # present when PPP is enabled for the seller and the product has not opted out; null when price_difference is null
              "US": 200,
              "IN": 100,
              "EC": 50
            },
            "is_pay_what_you_want": false,
            "recurrence_prices": { # present for membership products; otherwise null
              "monthly": {
                "price_cents": 300,
                "suggested_price_cents": null, # may return number if is_pay_what_you_want is true
                "purchasing_power_parity_prices": {
                  "US": 400,
                  "IN": 200,
                  "EC": 100
                }
              }
            }
          }
        ]
      }
    ]
  }, {...}, {...}]
}
```

### GET /products/:id

Retrieve the details of a product.

```
https://api.gumroad.com/v2/products/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **product** *(object)* — The product object
  - **custom_permalink** *(string | null)* — Custom URL slug for the product
  - **custom_receipt** *(string | null)* — Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead
  - **custom_receipt_text** *(string | null)* — Message shown on the buyer's receipt
  - **custom_view_content_button_text** *(string | null)* — Text on the receipt's button that opens the product
  - **custom_summary** *(string | null)* — Custom summary shown to buyers
  - **custom_html** *(string | null)* — Custom landing page HTML for the product
  - **custom_fields** *(array)* — Combined list of the seller's global checkout custom fields and the product's own custom fields
  - **additional_details** *(array)* — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out
  - **customizable_price** *(boolean | null)* — Whether pay-what-you-want pricing is enabled
  - **description** *(string | null)* — Product description
  - **deleted** *(boolean)* — Whether the product has been deleted
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed
  - **name** *(string)* — Product name
  - **preview_url** *(string | null)* — URL of the product preview
  - **require_shipping** *(boolean)* — Whether shipping info is required
  - **subscription_duration** *(string | null)* — Subscription billing interval
  - **published** *(boolean)* — Whether the product is published
  - **url** *(null)* — Deprecated, always null
  - **id** *(string)* — Unique identifier for the product
  - **price** *(number)* — Price in cents
  - **purchasing_power_parity_prices** *(object)* — Country-code-keyed prices adjusted for purchasing power parity (present when the seller has purchasing power parity enabled and the product has not opted out)
  - **currency** *(string)* — ISO currency code (e.g. "usd")
  - **taxonomy_id** *(number | null)* — Numeric category ID
  - **category** *(string | null)* — Full category path
  - **category_label** *(string | null)* — Human-readable category label
  - **short_url** *(string)* — Short Gumroad URL for the product
  - **thumbnail_url** *(string | null)* — URL of the product thumbnail image
  - **covers** *(array)* — Covers for the product, in display order
    - **id** *(string)* — Unique identifier for the cover
    - **url** *(string)* — Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)
    - **original_url** *(string)* — URL of the original uploaded asset
    - **thumbnail** *(string | null)* — Thumbnail URL for oEmbed covers; null otherwise
    - **type** *(string)* — One of "image", "video", "oembed", or "unsplash"
    - **filetype** *(string | null)* — File extension; null when no file is attached
    - **width** *(number)* — Display width in pixels
    - **height** *(number)* — Display height in pixels
    - **native_width** *(number)* — Intrinsic width of the source asset in pixels
    - **native_height** *(number)* — Intrinsic height of the source asset in pixels
  - **main_cover_id** *(string | null)* — ID of the first cover in display order; null when the product has no covers
  - **tags** *(array)* — Tags associated with the product
  - **formatted_price** *(string)* — Human-readable formatted price
  - **file_info** *(object)* — Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).
  - **bundle_products** *(array)* — Items contained in a bundle product; empty for non-bundle products
    - **product_id** *(string)* — External ID of the included product
    - **variant_id** *(string | null)* — External ID of the selected variant, if any
    - **quantity** *(number)* — Quantity of this item in the bundle
    - **position** *(number)* — Order of this item within the bundle
  - **sales_count** *(number)* — Total number of sales (available with the 'view_sales' or 'account' scope)
  - **sales_usd_cents** *(number)* — Total revenue in USD cents (available with the 'view_sales' or 'account' scope)
  - **is_tiered_membership** *(boolean)* — Whether this is a tiered membership product
  - **recurrences** *(array | null)* — Available subscription durations (present when is_tiered_membership is true; otherwise null)
  - **is_preorder** *(boolean)* — Whether the product is a preorder (present only for preorder products)
  - **is_in_preorder_state** *(boolean)* — Whether the preorder has not yet been released (present only for preorder products)
  - **release_at** *(string)* — Preorder release timestamp (present only for preorder products)
  - **custom_delivery_url** *(null)* — Deprecated, always null (present only with the 'view_sales' or 'account' scope)
  - **refund_policy** *(object)* — Product-level refund policy override state
    - **refund_period** *(string)* — "inherit" when the product uses the account default; otherwise "none", "7", "14", "30", or "183"
    - **title** *(string | null)* — Display title derived from the refund period; null when inherited
    - **fine_print** *(string | null)* — Fine print of the product-level policy; null when inherited
    - **inherited** *(boolean)* — Whether the product inherits the account-level refund policy
  - **rich_content** *(array)* — Product-level rich content pages
  - **has_same_rich_content_for_all_variants** *(boolean)* — Whether all variants share the product-level rich content
  - **files** *(array)* — Files attached to the product. Files whose backing S3 object is missing are omitted from the response.
    - **id** *(string)* — External ID of the file
    - **name** *(string | null)* — Display name of the file
    - **size** *(number | null)* — File size in bytes
    - **url** *(string)* — Signed download URL for uploaded files; raw URL for external-link files (filetype: "link")
    - **filetype** *(string)* — File extension (e.g. "pdf") or "link" for external URLs
    - **filegroup** *(string)* — Group classification (e.g. "audio", "video", "document")
    - **stream_only** *(boolean)* — True when downloads are disabled for this file and the buyer opens it in the player or in-browser reader instead
  - **variants** *(array)* — Variant categories and their options
    - **title** *(string)* — Variant category title (e.g. "Tier")
    - **options** *(array)* — Options within this variant category
      - **name** *(string)* — Option name
      - **price_difference** *(number | null)* — Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)
      - **purchasing_power_parity_prices** *(object | null)* — PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **is_pay_what_you_want** *(boolean)* — Whether this option is pay-what-you-want
      - **url** *(null)* — Deprecated, always null
      - **recurrence_prices** *(object | null)* — Prices per recurrence interval (present for membership products; otherwise null)
        - **price_cents** *(number)* — Price in cents for this recurrence
        - **suggested_price_cents** *(number | null)* — Suggested price in cents (may return a number if is_pay_what_you_want is true)
        - **purchasing_power_parity_prices** *(object)* — PPP-adjusted prices for this recurrence (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **rich_content** *(array)* — Per-variant rich content pages (omitted from GET /v2/products list responses)

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad products show A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "product": {
    "custom_permalink": null,
    "custom_receipt": null, # Deprecated, use custom_receipt_text
    "custom_receipt_text": "Thanks for your order!",
    "custom_view_content_button_text": "Open it",
    "custom_summary": "You'll get one PSD file.",
    "custom_html": null,
    "custom_fields": [],
    "additional_details": [{ "name": "Format", "value": "PSD" }, { "name": "Pages", "value": "12" }],
    "customizable_price": null,
    "description": "I made this for fun.",
    "deleted": false,
    "max_purchase_count": null,
    "name": "Pencil Icon PSD",
    "preview_url": null,
    "require_shipping": false,
    "subscription_duration": null,
    "published": true,
    "url": null, # Deprecated, always null
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "price": 100,
    "taxonomy_id": 123,
    "category": "design/ui-and-web/figma",
    "category_label": "Figma",
    "purchasing_power_parity_prices": {
      "US": 100,
      "IN": 50,
      "EC": 25
    },
    "currency": "usd",
    "short_url": "https://sahil.gumroad.com/l/pencil",
    "thumbnail_url": "https://public-files.gumroad.com/variants/72iaezqqthnj1350mdc618namqki/f2f9c6fc18a80b8bafa38f3562360c0e42507f1c0052dcb708593f7efa3bdab8",
    "tags": ["pencil", "icon"],
    "formatted_price": "$1",
    "file_info": {},
    "sales_count": 0, # available with the 'view_sales' or 'account' scope
    "sales_usd_cents": 0, # available with the 'view_sales' or 'account' scope
    "is_tiered_membership": true,
    "recurrences": ["monthly"], # if is_tiered_membership is true, renders list of available subscription durations; otherwise null
    "variants": [
      {
        "title": "Tier",
        "options": [
          {
            "name": "First Tier",
            "price_difference": 0, # 0 for tiered membership options; non-zero for non-membership options with a price bump
            "purchasing_power_parity_prices": { # present when PPP is enabled for the seller and the product has not opted out; null when price_difference is null
              "US": 200,
              "IN": 100,
              "EC": 50
            },
            "is_pay_what_you_want": false,
            "recurrence_prices": { # present for membership products; otherwise null
              "monthly": {
                "price_cents": 300,
                "suggested_price_cents": null, # may return number if is_pay_what_you_want is true
                "purchasing_power_parity_prices": {
                  "US": 400,
                  "IN": 200,
                  "EC": 100
                }
              }
            }
          }
        ]
      }
    ]
  }
}
```

### POST /products

Create a new product. The product is published immediately unless you pass `draft=true` or `published=false`. If publishing is blocked (for example, your email address is not confirmed or no payout method is set up), the product is saved as a draft and the response includes a `warning` explaining why; publish it later with `PUT /v2/products/:id/enable`. Requires the `edit_products` or `account` scope.

```
https://api.gumroad.com/v2/products
```

#### Parameters:

- **draft** (optional, true or false, default false) save as an unpublished draft instead of publishing
- **published** (optional, true or false, default true) false saves as an unpublished draft, same as draft=true
- **native_type** (optional, "digital" (default), "course", "ebook", "membership", "bundle", "coffee", "call", or "commission") cannot be changed later
- **name** (required)
- **description** (optional) HTML
- **custom_permalink** (optional)
- **price** (required) in the smallest currency unit (e.g. cents)
- **price_currency_type** (optional) ISO currency code; defaults to your account currency
- **subscription_duration** (optional, membership only, "monthly", "quarterly", "biannually", "yearly", or "every_two_years")
- **customizable_price** (optional, true or false) pay-what-you-want
- **suggested_price_cents** (optional)
- **max_purchase_count** (optional)
- **category** (optional) full category path from GET /v2/categories, e.g. "design/ui-and-web/figma"; cannot be sent with taxonomy_id
- **taxonomy_id** (optional) numeric category ID; alias for category, cannot be sent with category
- **tags** (optional) array of tag strings
- **additional_details** (optional) array of { name, value } rows for the product page's Additional details section, in display order; each row needs a name
- **custom_summary** (optional)
- **refund_period** (optional, "inherit", "none", "7", "14", "30", or "183") sets a product-level refund policy; "inherit" uses the account default. Only available when the account-level refund policy is not in effect; otherwise use PUT /v2/refund_policy
- **refund_fine_print** (optional) fine print for the product-level refund policy; requires refund_period unless the product already has one enabled, and cannot be combined with refund_period "inherit". Empty string clears it
- **rich_content** (optional) array of { id, title, description, layout } pages; description is a ProseMirror doc; layout is "list" (default) or "grid". Responses include layout only for grid pages
- **files** (optional) array of files to attach — see [Attaching to a product](https://gumroad.com/api/files.md)

Cover images and thumbnails are attached separately via `POST /v2/products/:id/covers` and `POST /v2/products/:id/thumbnail`.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **product** *(object)* — The product object
  - **custom_permalink** *(string | null)* — Custom URL slug for the product
  - **custom_receipt** *(string | null)* — Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead
  - **custom_receipt_text** *(string | null)* — Message shown on the buyer's receipt
  - **custom_view_content_button_text** *(string | null)* — Text on the receipt's button that opens the product
  - **custom_summary** *(string | null)* — Custom summary shown to buyers
  - **custom_html** *(string | null)* — Custom landing page HTML for the product
  - **custom_fields** *(array)* — Combined list of the seller's global checkout custom fields and the product's own custom fields
  - **additional_details** *(array)* — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out
  - **customizable_price** *(boolean | null)* — Whether pay-what-you-want pricing is enabled
  - **description** *(string | null)* — Product description
  - **deleted** *(boolean)* — Whether the product has been deleted
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed
  - **name** *(string)* — Product name
  - **preview_url** *(string | null)* — URL of the product preview
  - **require_shipping** *(boolean)* — Whether shipping info is required
  - **subscription_duration** *(string | null)* — Subscription billing interval
  - **published** *(boolean)* — Whether the product is published
  - **url** *(null)* — Deprecated, always null
  - **id** *(string)* — Unique identifier for the product
  - **price** *(number)* — Price in cents
  - **purchasing_power_parity_prices** *(object)* — Country-code-keyed prices adjusted for purchasing power parity (present when the seller has purchasing power parity enabled and the product has not opted out)
  - **currency** *(string)* — ISO currency code (e.g. "usd")
  - **taxonomy_id** *(number | null)* — Numeric category ID
  - **category** *(string | null)* — Full category path
  - **category_label** *(string | null)* — Human-readable category label
  - **short_url** *(string)* — Short Gumroad URL for the product
  - **thumbnail_url** *(string | null)* — URL of the product thumbnail image
  - **covers** *(array)* — Covers for the product, in display order
    - **id** *(string)* — Unique identifier for the cover
    - **url** *(string)* — Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)
    - **original_url** *(string)* — URL of the original uploaded asset
    - **thumbnail** *(string | null)* — Thumbnail URL for oEmbed covers; null otherwise
    - **type** *(string)* — One of "image", "video", "oembed", or "unsplash"
    - **filetype** *(string | null)* — File extension; null when no file is attached
    - **width** *(number)* — Display width in pixels
    - **height** *(number)* — Display height in pixels
    - **native_width** *(number)* — Intrinsic width of the source asset in pixels
    - **native_height** *(number)* — Intrinsic height of the source asset in pixels
  - **main_cover_id** *(string | null)* — ID of the first cover in display order; null when the product has no covers
  - **tags** *(array)* — Tags associated with the product
  - **formatted_price** *(string)* — Human-readable formatted price
  - **file_info** *(object)* — Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).
  - **bundle_products** *(array)* — Items contained in a bundle product; empty for non-bundle products
    - **product_id** *(string)* — External ID of the included product
    - **variant_id** *(string | null)* — External ID of the selected variant, if any
    - **quantity** *(number)* — Quantity of this item in the bundle
    - **position** *(number)* — Order of this item within the bundle
  - **sales_count** *(number)* — Total number of sales (available with the 'view_sales' or 'account' scope)
  - **sales_usd_cents** *(number)* — Total revenue in USD cents (available with the 'view_sales' or 'account' scope)
  - **is_tiered_membership** *(boolean)* — Whether this is a tiered membership product
  - **recurrences** *(array | null)* — Available subscription durations (present when is_tiered_membership is true; otherwise null)
  - **is_preorder** *(boolean)* — Whether the product is a preorder (present only for preorder products)
  - **is_in_preorder_state** *(boolean)* — Whether the preorder has not yet been released (present only for preorder products)
  - **release_at** *(string)* — Preorder release timestamp (present only for preorder products)
  - **custom_delivery_url** *(null)* — Deprecated, always null (present only with the 'view_sales' or 'account' scope)
  - **refund_policy** *(object)* — Product-level refund policy override state
    - **refund_period** *(string)* — "inherit" when the product uses the account default; otherwise "none", "7", "14", "30", or "183"
    - **title** *(string | null)* — Display title derived from the refund period; null when inherited
    - **fine_print** *(string | null)* — Fine print of the product-level policy; null when inherited
    - **inherited** *(boolean)* — Whether the product inherits the account-level refund policy
  - **rich_content** *(array)* — Product-level rich content pages
  - **has_same_rich_content_for_all_variants** *(boolean)* — Whether all variants share the product-level rich content
  - **files** *(array)* — Files attached to the product. Files whose backing S3 object is missing are omitted from the response.
    - **id** *(string)* — External ID of the file
    - **name** *(string | null)* — Display name of the file
    - **size** *(number | null)* — File size in bytes
    - **url** *(string)* — Signed download URL for uploaded files; raw URL for external-link files (filetype: "link")
    - **filetype** *(string)* — File extension (e.g. "pdf") or "link" for external URLs
    - **filegroup** *(string)* — Group classification (e.g. "audio", "video", "document")
    - **stream_only** *(boolean)* — True when downloads are disabled for this file and the buyer opens it in the player or in-browser reader instead
  - **variants** *(array)* — Variant categories and their options
    - **title** *(string)* — Variant category title (e.g. "Tier")
    - **options** *(array)* — Options within this variant category
      - **name** *(string)* — Option name
      - **price_difference** *(number | null)* — Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)
      - **purchasing_power_parity_prices** *(object | null)* — PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **is_pay_what_you_want** *(boolean)* — Whether this option is pay-what-you-want
      - **url** *(null)* — Deprecated, always null
      - **recurrence_prices** *(object | null)* — Prices per recurrence interval (present for membership products; otherwise null)
        - **price_cents** *(number)* — Price in cents for this recurrence
        - **suggested_price_cents** *(number | null)* — Suggested price in cents (may return a number if is_pay_what_you_want is true)
        - **purchasing_power_parity_prices** *(object)* — PPP-adjusted prices for this recurrence (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **rich_content** *(array)* — Per-variant rich content pages (omitted from GET /v2/products list responses)
- **warning** *(string)* — Explains why the product was saved as a draft instead of being published (for example, an unconfirmed email address; publish it later with PUT /v2/products/:id/enable), or that a post-publish step failed. Check the product's published field for its actual state. (present when publishing did not fully succeed)

cURL example:

```
curl https://api.gumroad.com/v2/products \
  -d "access_token=ACCESS_TOKEN" \
  -d "native_type=digital" \
  -d "name=Pencil Icon PSD" \
  -d "price=100" \
  -d "price_currency_type=usd" \
  -d "category=design/ui-and-web/figma" \
  -X POST
```

Gumroad CLI:

```
gumroad products create --type digital \
  --name "Pencil Icon PSD" \
  --price 1.00 \
  --currency usd
```

Example response:

```
{
  "success": true,
  "product": {
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "name": "Pencil Icon PSD",
    "price": 100,
    "currency": "usd",
    "taxonomy_id": 123,
    "category": "design/ui-and-web/figma",
    "category_label": "Figma",
    "published": true,
    "files": [],
    "covers": [],
    "main_cover_id": null,
    "rich_content": [],
    "has_same_rich_content_for_all_variants": true
# ...remaining product fields
  }
}
```

### PUT /products/:id

Update an existing product. Send only the fields you want to change. Sending `files`, `tags`, or `rich_content` replaces the entire collection. Requires the `edit_products` or `account` scope.

```
https://api.gumroad.com/v2/products/:id
```

#### Parameters:

- **name** (optional)
- **description** (optional) HTML
- **custom_permalink** (optional)
- **price** (optional) in the smallest currency unit; not allowed for tiered memberships — use the variant endpoints to manage tier pricing
- **price_currency_type** (optional) ISO currency code
- **customizable_price** (optional, true or false)
- **suggested_price_cents** (optional)
- **max_purchase_count** (optional)
- **quantity_enabled** (optional, true or false)
- **is_adult** (optional, true or false)
- **display_product_reviews** (optional, true or false)
- **should_show_sales_count** (optional, true or false)
- **category** (optional) full category path from GET /v2/categories, e.g. "design/ui-and-web/figma"; cannot be sent with taxonomy_id
- **taxonomy_id** (optional) numeric category ID; alias for category, cannot be sent with category
- **tags** (optional) array of tag strings; full replacement
- **additional_details** (optional) array of { name, value } rows for the product page's Additional details section, in display order; each row needs a name, and the list replaces the current rows. Omit it to keep them, or send an empty array to clear them
- **custom_receipt** (optional, deprecated) legacy receipt text field, no longer shown on receipts; use custom_receipt_text
- **custom_receipt_text** (optional) message shown on the buyer's receipt, up to 500 characters; an empty string clears it
- **custom_view_content_button_text** (optional) text on the receipt's button that opens the product, up to 26 characters; an empty string clears it
- **custom_summary** (optional)
- **refund_period** (optional, "inherit", "none", "7", "14", "30", or "183") sets a product-level refund policy; "inherit" switches the product back to the account default. Only available when the account-level refund policy is not in effect; otherwise use PUT /v2/refund_policy
- **refund_fine_print** (optional) fine print for the product-level refund policy; requires refund_period unless the product already has one enabled, and cannot be combined with refund_period "inherit". Empty string clears it
- **custom_html** (optional) custom landing page HTML; null or empty string clears it
- **cover_ids** (optional) array of cover GUIDs in display order
- **rich_content** (optional) array of pages; full replacement. Each page takes an optional layout, "list" or "grid"; a page sent with its id and no layout keeps the layout it has
- **has_same_rich_content_for_all_variants** (optional, true or false) switches between product-level and per-variant rich content
- **files** (optional) array of files; full replacement — see [Attaching to a product](https://gumroad.com/api/files.md) for how to keep existing files

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **product** *(object)* — The product object
  - **custom_permalink** *(string | null)* — Custom URL slug for the product
  - **custom_receipt** *(string | null)* — Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead
  - **custom_receipt_text** *(string | null)* — Message shown on the buyer's receipt
  - **custom_view_content_button_text** *(string | null)* — Text on the receipt's button that opens the product
  - **custom_summary** *(string | null)* — Custom summary shown to buyers
  - **custom_html** *(string | null)* — Custom landing page HTML for the product
  - **custom_fields** *(array)* — Combined list of the seller's global checkout custom fields and the product's own custom fields
  - **additional_details** *(array)* — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out
  - **customizable_price** *(boolean | null)* — Whether pay-what-you-want pricing is enabled
  - **description** *(string | null)* — Product description
  - **deleted** *(boolean)* — Whether the product has been deleted
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed
  - **name** *(string)* — Product name
  - **preview_url** *(string | null)* — URL of the product preview
  - **require_shipping** *(boolean)* — Whether shipping info is required
  - **subscription_duration** *(string | null)* — Subscription billing interval
  - **published** *(boolean)* — Whether the product is published
  - **url** *(null)* — Deprecated, always null
  - **id** *(string)* — Unique identifier for the product
  - **price** *(number)* — Price in cents
  - **purchasing_power_parity_prices** *(object)* — Country-code-keyed prices adjusted for purchasing power parity (present when the seller has purchasing power parity enabled and the product has not opted out)
  - **currency** *(string)* — ISO currency code (e.g. "usd")
  - **taxonomy_id** *(number | null)* — Numeric category ID
  - **category** *(string | null)* — Full category path
  - **category_label** *(string | null)* — Human-readable category label
  - **short_url** *(string)* — Short Gumroad URL for the product
  - **thumbnail_url** *(string | null)* — URL of the product thumbnail image
  - **covers** *(array)* — Covers for the product, in display order
    - **id** *(string)* — Unique identifier for the cover
    - **url** *(string)* — Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)
    - **original_url** *(string)* — URL of the original uploaded asset
    - **thumbnail** *(string | null)* — Thumbnail URL for oEmbed covers; null otherwise
    - **type** *(string)* — One of "image", "video", "oembed", or "unsplash"
    - **filetype** *(string | null)* — File extension; null when no file is attached
    - **width** *(number)* — Display width in pixels
    - **height** *(number)* — Display height in pixels
    - **native_width** *(number)* — Intrinsic width of the source asset in pixels
    - **native_height** *(number)* — Intrinsic height of the source asset in pixels
  - **main_cover_id** *(string | null)* — ID of the first cover in display order; null when the product has no covers
  - **tags** *(array)* — Tags associated with the product
  - **formatted_price** *(string)* — Human-readable formatted price
  - **file_info** *(object)* — Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).
  - **bundle_products** *(array)* — Items contained in a bundle product; empty for non-bundle products
    - **product_id** *(string)* — External ID of the included product
    - **variant_id** *(string | null)* — External ID of the selected variant, if any
    - **quantity** *(number)* — Quantity of this item in the bundle
    - **position** *(number)* — Order of this item within the bundle
  - **sales_count** *(number)* — Total number of sales (available with the 'view_sales' or 'account' scope)
  - **sales_usd_cents** *(number)* — Total revenue in USD cents (available with the 'view_sales' or 'account' scope)
  - **is_tiered_membership** *(boolean)* — Whether this is a tiered membership product
  - **recurrences** *(array | null)* — Available subscription durations (present when is_tiered_membership is true; otherwise null)
  - **is_preorder** *(boolean)* — Whether the product is a preorder (present only for preorder products)
  - **is_in_preorder_state** *(boolean)* — Whether the preorder has not yet been released (present only for preorder products)
  - **release_at** *(string)* — Preorder release timestamp (present only for preorder products)
  - **custom_delivery_url** *(null)* — Deprecated, always null (present only with the 'view_sales' or 'account' scope)
  - **refund_policy** *(object)* — Product-level refund policy override state
    - **refund_period** *(string)* — "inherit" when the product uses the account default; otherwise "none", "7", "14", "30", or "183"
    - **title** *(string | null)* — Display title derived from the refund period; null when inherited
    - **fine_print** *(string | null)* — Fine print of the product-level policy; null when inherited
    - **inherited** *(boolean)* — Whether the product inherits the account-level refund policy
  - **rich_content** *(array)* — Product-level rich content pages
  - **has_same_rich_content_for_all_variants** *(boolean)* — Whether all variants share the product-level rich content
  - **files** *(array)* — Files attached to the product. Files whose backing S3 object is missing are omitted from the response.
    - **id** *(string)* — External ID of the file
    - **name** *(string | null)* — Display name of the file
    - **size** *(number | null)* — File size in bytes
    - **url** *(string)* — Signed download URL for uploaded files; raw URL for external-link files (filetype: "link")
    - **filetype** *(string)* — File extension (e.g. "pdf") or "link" for external URLs
    - **filegroup** *(string)* — Group classification (e.g. "audio", "video", "document")
    - **stream_only** *(boolean)* — True when downloads are disabled for this file and the buyer opens it in the player or in-browser reader instead
  - **variants** *(array)* — Variant categories and their options
    - **title** *(string)* — Variant category title (e.g. "Tier")
    - **options** *(array)* — Options within this variant category
      - **name** *(string)* — Option name
      - **price_difference** *(number | null)* — Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)
      - **purchasing_power_parity_prices** *(object | null)* — PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **is_pay_what_you_want** *(boolean)* — Whether this option is pay-what-you-want
      - **url** *(null)* — Deprecated, always null
      - **recurrence_prices** *(object | null)* — Prices per recurrence interval (present for membership products; otherwise null)
        - **price_cents** *(number)* — Price in cents for this recurrence
        - **suggested_price_cents** *(number | null)* — Suggested price in cents (may return a number if is_pay_what_you_want is true)
        - **purchasing_power_parity_prices** *(object)* — PPP-adjusted prices for this recurrence (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **rich_content** *(array)* — Per-variant rich content pages (omitted from GET /v2/products list responses)
- **warning** *(string)* — Warning about offer codes that became invalid for the product, or custom HTML that has no buy element. (present when there is an advisory warning after the update)
- **file_id_mappings** *(object)* — Map of client file ids (files[][id] or files[][external_id]) to the canonical ProductFile id. Use this after attaching a newly uploaded file so a follow-up variant or rich_content write can reference it without GET-diffing the file list. (present when at least one files entry remapped a client id)

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA== \
  -d "access_token=ACCESS_TOKEN" \
  -d "name=Pencil Icon PSD v2" \
  -d "max_purchase_count=100" \
  -d "category=design/ui-and-web/figma" \
  -X PUT
```

Gumroad CLI:

```
gumroad products update A-m3CDDC5dlrSdKZp0RFhA== \
  --name "Pencil Icon PSD v2" \
  --max-purchase-count 100
```

Example response:

```
{
  "success": true,
  "product": {
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "name": "Pencil Icon PSD v2",
    "max_purchase_count": 100,
    "files": [
      {
        "id": "K7QmZw==",
        "name": "Pencil Icon",
        "size": 102400,
        "url": "https://api.gumroad.com/r/...signed...",
        "filetype": "psd",
        "filegroup": "image",
        "stream_only": false
      }
    ]
# ...remaining product fields
  }
}
```

#### Custom HTML landing pages

A product can have one custom HTML landing page, stored in its `custom_html` field. While it's set and the product is published, buyers see it instead of the default product page. Authenticate with a Bearer token that has the `edit_products` scope.

- `GET /v2/products/:id` returns the `custom_html` field.
- `PUT /v2/products/:id` sets it; send `null` or an empty string to clear it.
- `POST /v2/products/:id/preview_custom_html` returns the sanitized HTML and a sanitization report without saving — use it to iterate before you publish.
- Both `PUT` and preview return a `sanitization_report` listing what was stripped.
- Both `PUT` and preview return a top-level `warning` if the custom HTML has no `data-gumroad-action="buy"` element or `gumroad:checkout` postMessage. A waitlist form or `gumroad:waitlist` postMessage stands in for it while the product takes waitlist signups.
- A successful `PUT` also returns `previous_custom_html` (the prior value, for one-step rollback) and the live `landing_url`.
- Links to your own Gumroad pages (your storefront, your other products) navigate the visitor's tab as ordinary links — no `target="_blank"` needed. Links to other sites still open in a new tab.
- Only the latest version is stored — there's no history, so keep your source under version control.
- The HTML is capped at 500,000 characters.
- Rate limits per token: 30 `PUT`s/min, 60 previews/min.

cURL example:

```
curl https://api.gumroad.com/v2/products/<permalink> \
  -X PUT \
  -H "Authorization: Bearer <user_api_token>" \
  -H "Content-Type: application/json" \
  -d '{"custom_html":"<main><h1>My landing page</h1></main>"}'
```

Gumroad CLI:

```
gumroad products page preview <permalink> ./landing.html
gumroad products page publish <permalink> ./landing.html
```

Your HTML is sanitized — disallowed tags and attributes are stripped — then served inside a sandboxed iframe (`sandbox="allow-scripts allow-forms allow-popups allow-popups-to-escape-sandbox"`).

It can:

- Run inline JavaScript for animations, scroll effects, sticky headers, and modals.
- Load scripts from the Tailwind, jsDelivr, and unpkg CDNs.
- Load fonts from Google Fonts and Bunny Fonts.
- Load images and media from Gumroad only — e.g. your product's covers and thumbnail.
- Submit forms in-page with JavaScript.
- Open links in a new tab or window.

It can't:

- Read your Gumroad cookies or session — it runs on an opaque origin.
- Touch the parent page.
- Download files. The sandbox omits `allow-downloads`, so a link to a PDF, zip, or any other file the browser would download is cancelled — silently, with no error anywhere, so the link just looks dead. `target="_blank"` does not work around it. Deliver the file as product content and link to the product instead.
- Make `fetch`, `XHR`, or WebSocket requests (`connect-src 'none'`).
- Load images or media from any non-Gumroad host.
- Submit forms to external URLs — off-site `action` attributes are stripped.

Every external load is restricted to Gumroad's CDN (images and media) or the named font and script CDNs above, so the page has no arbitrary-host network channel — it can't beacon data off to a server you control.

##### Live values and buy buttons

Mark elements with data attributes that Gumroad fills in server-side so the page always shows current values and a working checkout button:

- `data-gumroad-field="name|price|description|rating|review-count"` — the element's contents are replaced with the product's current value (HTML-escaped). `price` is the amount a first-time buyer pays: a discount code in the visitor's link is applied, otherwise your default offer code is, and a membership is quoted at its default recurrence — matching the native product page this HTML replaces. `rating` and `review-count` leave the element's existing contents alone when reviews are hidden on the product or it has none yet, so write your own fallback text inside them.
- `data-gumroad-field="original-price"` — the amount before the discount that `price` shows, so the two can be paired for a strikethrough. It is written only while something comes off, so leave the element empty and it stays empty at full price.
- `data-gumroad-field="refund-policy"` and `data-gumroad-field="refund-policy-fine-print"` — the title and fine print of the refund policy the native product page shows (the account-level policy when it is on, otherwise the product's own). The fine print keeps its paragraphs and line breaks. If the waitlist is open or you have no policy, both elements keep your text. If the policy has no fine print, only the fine print element keeps your text.
- `data-gumroad-field="price"` together with `data-gumroad-option="<variant name>"` — replaced with that variant's, version's or tier's current price instead, priced the same way. A name the product doesn't have leaves the element's own text alone, so write your set price inside it as a fallback.
- `data-gumroad-action="buy"` — wires the element up to launch the Gumroad checkout. Works on any tag (`<a>`, `<button>`, `<div>`).

For products with selection state, set the choice directly on the buy element. Invalid values silently fall back to the product defaults — they won't break the page.

- `data-gumroad-option="<variant name>"` — products with variants/versions/tiers.
- `data-gumroad-quantity="<integer>"` — products with quantity enabled.
- `data-gumroad-price="<decimal>"` — pay-what-you-want products; major units (e.g. `"9.99"`).
- `data-gumroad-recurrence="monthly|quarterly|biannually|yearly|every_two_years"` — membership/subscription products.

Example buy buttons:

```
<a data-gumroad-action="buy">Buy now</a>
<a data-gumroad-action="buy" data-gumroad-option="Pro" data-gumroad-recurrence="yearly">Buy Pro – $99/year</a>
<button data-gumroad-action="buy" data-gumroad-quantity="2">Buy 2 seats</button>
```

To collect waitlist signups before launch, add a `form[data-gumroad-waitlist]` with an email input. Gumroad sends the email and writes its reply into an optional `[data-gumroad-waitlist-message]` element. An inline `<script>` on the page can instead post `{ type: "gumroad:waitlist", email, requestId }`, with a string `requestId`, to the parent and read the `gumroad:waitlist:result` reply. The reply carries `success`, `message`, and the same `requestId`. Either only works while the product is unpublished with its waitlist turned on, and visitors see your page before launch only if it has the form or the hook; otherwise they get Gumroad's own waitlist page. Once the product is published, `<html>` gets `data-gumroad-launched` and the form stops working, so hide it with that attribute and keep a buy element on the page.

Example waitlist form:

```
<form data-gumroad-waitlist>
  <input type="email" name="email" required placeholder="you@example.com" />
  <button type="submit">Notify me</button>
  <p data-gumroad-waitlist-message></p>
</form>
<style>
  html[data-gumroad-launched] form[data-gumroad-waitlist] { display: none; }
</style>
```

### DELETE /products/:id

Permanently delete a product.

```
https://api.gumroad.com/v2/products/:id
```

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA== \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad products delete A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "message": "The product has been deleted successfully."
}
```

### PUT /products/:id/enable

Enable an existing product.

```
https://api.gumroad.com/v2/products/:id/enable
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **product** *(object)* — The product object
  - **custom_permalink** *(string | null)* — Custom URL slug for the product
  - **custom_receipt** *(string | null)* — Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead
  - **custom_receipt_text** *(string | null)* — Message shown on the buyer's receipt
  - **custom_view_content_button_text** *(string | null)* — Text on the receipt's button that opens the product
  - **custom_summary** *(string | null)* — Custom summary shown to buyers
  - **custom_html** *(string | null)* — Custom landing page HTML for the product
  - **custom_fields** *(array)* — Combined list of the seller's global checkout custom fields and the product's own custom fields
  - **additional_details** *(array)* — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out
  - **customizable_price** *(boolean | null)* — Whether pay-what-you-want pricing is enabled
  - **description** *(string | null)* — Product description
  - **deleted** *(boolean)* — Whether the product has been deleted
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed
  - **name** *(string)* — Product name
  - **preview_url** *(string | null)* — URL of the product preview
  - **require_shipping** *(boolean)* — Whether shipping info is required
  - **subscription_duration** *(string | null)* — Subscription billing interval
  - **published** *(boolean)* — Whether the product is published
  - **url** *(null)* — Deprecated, always null
  - **id** *(string)* — Unique identifier for the product
  - **price** *(number)* — Price in cents
  - **purchasing_power_parity_prices** *(object)* — Country-code-keyed prices adjusted for purchasing power parity (present when the seller has purchasing power parity enabled and the product has not opted out)
  - **currency** *(string)* — ISO currency code (e.g. "usd")
  - **taxonomy_id** *(number | null)* — Numeric category ID
  - **category** *(string | null)* — Full category path
  - **category_label** *(string | null)* — Human-readable category label
  - **short_url** *(string)* — Short Gumroad URL for the product
  - **thumbnail_url** *(string | null)* — URL of the product thumbnail image
  - **covers** *(array)* — Covers for the product, in display order
    - **id** *(string)* — Unique identifier for the cover
    - **url** *(string)* — Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)
    - **original_url** *(string)* — URL of the original uploaded asset
    - **thumbnail** *(string | null)* — Thumbnail URL for oEmbed covers; null otherwise
    - **type** *(string)* — One of "image", "video", "oembed", or "unsplash"
    - **filetype** *(string | null)* — File extension; null when no file is attached
    - **width** *(number)* — Display width in pixels
    - **height** *(number)* — Display height in pixels
    - **native_width** *(number)* — Intrinsic width of the source asset in pixels
    - **native_height** *(number)* — Intrinsic height of the source asset in pixels
  - **main_cover_id** *(string | null)* — ID of the first cover in display order; null when the product has no covers
  - **tags** *(array)* — Tags associated with the product
  - **formatted_price** *(string)* — Human-readable formatted price
  - **file_info** *(object)* — Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).
  - **bundle_products** *(array)* — Items contained in a bundle product; empty for non-bundle products
    - **product_id** *(string)* — External ID of the included product
    - **variant_id** *(string | null)* — External ID of the selected variant, if any
    - **quantity** *(number)* — Quantity of this item in the bundle
    - **position** *(number)* — Order of this item within the bundle
  - **sales_count** *(number)* — Total number of sales (available with the 'view_sales' or 'account' scope)
  - **sales_usd_cents** *(number)* — Total revenue in USD cents (available with the 'view_sales' or 'account' scope)
  - **is_tiered_membership** *(boolean)* — Whether this is a tiered membership product
  - **recurrences** *(array | null)* — Available subscription durations (present when is_tiered_membership is true; otherwise null)
  - **is_preorder** *(boolean)* — Whether the product is a preorder (present only for preorder products)
  - **is_in_preorder_state** *(boolean)* — Whether the preorder has not yet been released (present only for preorder products)
  - **release_at** *(string)* — Preorder release timestamp (present only for preorder products)
  - **custom_delivery_url** *(null)* — Deprecated, always null (present only with the 'view_sales' or 'account' scope)
  - **refund_policy** *(object)* — Product-level refund policy override state
    - **refund_period** *(string)* — "inherit" when the product uses the account default; otherwise "none", "7", "14", "30", or "183"
    - **title** *(string | null)* — Display title derived from the refund period; null when inherited
    - **fine_print** *(string | null)* — Fine print of the product-level policy; null when inherited
    - **inherited** *(boolean)* — Whether the product inherits the account-level refund policy
  - **rich_content** *(array)* — Product-level rich content pages
  - **has_same_rich_content_for_all_variants** *(boolean)* — Whether all variants share the product-level rich content
  - **files** *(array)* — Files attached to the product. Files whose backing S3 object is missing are omitted from the response.
    - **id** *(string)* — External ID of the file
    - **name** *(string | null)* — Display name of the file
    - **size** *(number | null)* — File size in bytes
    - **url** *(string)* — Signed download URL for uploaded files; raw URL for external-link files (filetype: "link")
    - **filetype** *(string)* — File extension (e.g. "pdf") or "link" for external URLs
    - **filegroup** *(string)* — Group classification (e.g. "audio", "video", "document")
    - **stream_only** *(boolean)* — True when downloads are disabled for this file and the buyer opens it in the player or in-browser reader instead
  - **variants** *(array)* — Variant categories and their options
    - **title** *(string)* — Variant category title (e.g. "Tier")
    - **options** *(array)* — Options within this variant category
      - **name** *(string)* — Option name
      - **price_difference** *(number | null)* — Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)
      - **purchasing_power_parity_prices** *(object | null)* — PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **is_pay_what_you_want** *(boolean)* — Whether this option is pay-what-you-want
      - **url** *(null)* — Deprecated, always null
      - **recurrence_prices** *(object | null)* — Prices per recurrence interval (present for membership products; otherwise null)
        - **price_cents** *(number)* — Price in cents for this recurrence
        - **suggested_price_cents** *(number | null)* — Suggested price in cents (may return a number if is_pay_what_you_want is true)
        - **purchasing_power_parity_prices** *(object)* — PPP-adjusted prices for this recurrence (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **rich_content** *(array)* — Per-variant rich content pages (omitted from GET /v2/products list responses)

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/enable \
  -d "access_token=ACCESS_TOKEN" \
  -X PUT
```

Gumroad CLI:

```
gumroad products publish A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "product": {
    "custom_permalink": null,
    "custom_receipt": null, # Deprecated, use custom_receipt_text
    "custom_receipt_text": "Thanks for your order!",
    "custom_view_content_button_text": "Open it",
    "custom_summary": "You'll get one PSD file.",
    "custom_fields": [],
    "additional_details": [{ "name": "Format", "value": "PSD" }, { "name": "Pages", "value": "12" }],
    "customizable_price": null,
    "description": "I made this for fun.",
    "deleted": false,
    "max_purchase_count": null,
    "name": "Pencil Icon PSD",
    "preview_url": null,
    "require_shipping": false,
    "subscription_duration": null,
    "published": true,
    "url": null, # Deprecated, always null
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "price": 100,
    "purchasing_power_parity_prices": {
      "US": 100,
      "IN": 50,
      "EC": 25
    },
    "currency": "usd",
    "short_url": "https://sahil.gumroad.com/l/pencil",
    "thumbnail_url": "https://public-files.gumroad.com/variants/72iaezqqthnj1350mdc618namqki/f2f9c6fc18a80b8bafa38f3562360c0e42507f1c0052dcb708593f7efa3bdab8",
    "tags": ["pencil", "icon"],
    "formatted_price": "$1",
    "file_info": {},
    "sales_count": 0, # available with the 'view_sales' or 'account' scope
    "sales_usd_cents": 0, # available with the 'view_sales' or 'account' scope
    "is_tiered_membership": true,
    "recurrences": ["monthly"], # if is_tiered_membership is true, renders list of available subscription durations; otherwise null
    "variants": [
      {
        "title": "Tier",
        "options": [
          {
            "name": "First Tier",
            "price_difference": 0, # 0 for tiered membership options; non-zero for non-membership options with a price bump
            "purchasing_power_parity_prices": { # present when PPP is enabled for the seller and the product has not opted out; null when price_difference is null
              "US": 200,
              "IN": 100,
              "EC": 50
            },
            "is_pay_what_you_want": false,
            "recurrence_prices": { # present for membership products; otherwise null
              "monthly": {
                "price_cents": 300,
                "suggested_price_cents": null, # may return number if is_pay_what_you_want is true
                "purchasing_power_parity_prices": {
                  "US": 400,
                  "IN": 200,
                  "EC": 100
                }
              }
            }
          }
        ]
      }
    ]
  }
}
```

### PUT /products/:id/disable

Disable an existing product.

```
https://api.gumroad.com/v2/products/:id/disable
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **product** *(object)* — The product object
  - **custom_permalink** *(string | null)* — Custom URL slug for the product
  - **custom_receipt** *(string | null)* — Deprecated legacy receipt text field. Receipt text saved in the product editor is returned in custom_receipt_text instead
  - **custom_receipt_text** *(string | null)* — Message shown on the buyer's receipt
  - **custom_view_content_button_text** *(string | null)* — Text on the receipt's button that opens the product
  - **custom_summary** *(string | null)* — Custom summary shown to buyers
  - **custom_html** *(string | null)* — Custom landing page HTML for the product
  - **custom_fields** *(array)* — Combined list of the seller's global checkout custom fields and the product's own custom fields
  - **additional_details** *(array)* — Name and value rows shown under Additional details on the product page, in display order; rows with neither a name nor a value are left out
  - **customizable_price** *(boolean | null)* — Whether pay-what-you-want pricing is enabled
  - **description** *(string | null)* — Product description
  - **deleted** *(boolean)* — Whether the product has been deleted
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed
  - **name** *(string)* — Product name
  - **preview_url** *(string | null)* — URL of the product preview
  - **require_shipping** *(boolean)* — Whether shipping info is required
  - **subscription_duration** *(string | null)* — Subscription billing interval
  - **published** *(boolean)* — Whether the product is published
  - **url** *(null)* — Deprecated, always null
  - **id** *(string)* — Unique identifier for the product
  - **price** *(number)* — Price in cents
  - **purchasing_power_parity_prices** *(object)* — Country-code-keyed prices adjusted for purchasing power parity (present when the seller has purchasing power parity enabled and the product has not opted out)
  - **currency** *(string)* — ISO currency code (e.g. "usd")
  - **taxonomy_id** *(number | null)* — Numeric category ID
  - **category** *(string | null)* — Full category path
  - **category_label** *(string | null)* — Human-readable category label
  - **short_url** *(string)* — Short Gumroad URL for the product
  - **thumbnail_url** *(string | null)* — URL of the product thumbnail image
  - **covers** *(array)* — Covers for the product, in display order
    - **id** *(string)* — Unique identifier for the cover
    - **url** *(string)* — Display URL (retina variant for non-GIF images; original URL for GIFs, videos, and oEmbed covers)
    - **original_url** *(string)* — URL of the original uploaded asset
    - **thumbnail** *(string | null)* — Thumbnail URL for oEmbed covers; null otherwise
    - **type** *(string)* — One of "image", "video", "oembed", or "unsplash"
    - **filetype** *(string | null)* — File extension; null when no file is attached
    - **width** *(number)* — Display width in pixels
    - **height** *(number)* — Display height in pixels
    - **native_width** *(number)* — Intrinsic width of the source asset in pixels
    - **native_height** *(number)* — Intrinsic height of the source asset in pixels
  - **main_cover_id** *(string | null)* — ID of the first cover in display order; null when the product has no covers
  - **tags** *(array)* — Tags associated with the product
  - **formatted_price** *(string)* — Human-readable formatted price
  - **file_info** *(object)* — Legacy single-file metadata; returns {} for products with 0 or 2+ files. For complete file state, fetch the product via GET /v2/products/:id and read the "files" array (not returned by GET /v2/products).
  - **bundle_products** *(array)* — Items contained in a bundle product; empty for non-bundle products
    - **product_id** *(string)* — External ID of the included product
    - **variant_id** *(string | null)* — External ID of the selected variant, if any
    - **quantity** *(number)* — Quantity of this item in the bundle
    - **position** *(number)* — Order of this item within the bundle
  - **sales_count** *(number)* — Total number of sales (available with the 'view_sales' or 'account' scope)
  - **sales_usd_cents** *(number)* — Total revenue in USD cents (available with the 'view_sales' or 'account' scope)
  - **is_tiered_membership** *(boolean)* — Whether this is a tiered membership product
  - **recurrences** *(array | null)* — Available subscription durations (present when is_tiered_membership is true; otherwise null)
  - **is_preorder** *(boolean)* — Whether the product is a preorder (present only for preorder products)
  - **is_in_preorder_state** *(boolean)* — Whether the preorder has not yet been released (present only for preorder products)
  - **release_at** *(string)* — Preorder release timestamp (present only for preorder products)
  - **custom_delivery_url** *(null)* — Deprecated, always null (present only with the 'view_sales' or 'account' scope)
  - **refund_policy** *(object)* — Product-level refund policy override state
    - **refund_period** *(string)* — "inherit" when the product uses the account default; otherwise "none", "7", "14", "30", or "183"
    - **title** *(string | null)* — Display title derived from the refund period; null when inherited
    - **fine_print** *(string | null)* — Fine print of the product-level policy; null when inherited
    - **inherited** *(boolean)* — Whether the product inherits the account-level refund policy
  - **rich_content** *(array)* — Product-level rich content pages
  - **has_same_rich_content_for_all_variants** *(boolean)* — Whether all variants share the product-level rich content
  - **files** *(array)* — Files attached to the product. Files whose backing S3 object is missing are omitted from the response.
    - **id** *(string)* — External ID of the file
    - **name** *(string | null)* — Display name of the file
    - **size** *(number | null)* — File size in bytes
    - **url** *(string)* — Signed download URL for uploaded files; raw URL for external-link files (filetype: "link")
    - **filetype** *(string)* — File extension (e.g. "pdf") or "link" for external URLs
    - **filegroup** *(string)* — Group classification (e.g. "audio", "video", "document")
    - **stream_only** *(boolean)* — True when downloads are disabled for this file and the buyer opens it in the player or in-browser reader instead
  - **variants** *(array)* — Variant categories and their options
    - **title** *(string)* — Variant category title (e.g. "Tier")
    - **options** *(array)* — Options within this variant category
      - **name** *(string)* — Option name
      - **price_difference** *(number | null)* — Price difference in cents from the base price (0 for membership tiers, whose prices are set via recurrence_prices)
      - **purchasing_power_parity_prices** *(object | null)* — PPP-adjusted prices for this option, computed from the base price plus price_difference; null for options whose price_difference is null (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **is_pay_what_you_want** *(boolean)* — Whether this option is pay-what-you-want
      - **url** *(null)* — Deprecated, always null
      - **recurrence_prices** *(object | null)* — Prices per recurrence interval (present for membership products; otherwise null)
        - **price_cents** *(number)* — Price in cents for this recurrence
        - **suggested_price_cents** *(number | null)* — Suggested price in cents (may return a number if is_pay_what_you_want is true)
        - **purchasing_power_parity_prices** *(object)* — PPP-adjusted prices for this recurrence (present when the seller has purchasing power parity enabled and the product has not opted out)
      - **rich_content** *(array)* — Per-variant rich content pages (omitted from GET /v2/products list responses)

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/disable \
  -d "access_token=ACCESS_TOKEN" \
  -X PUT
```

Gumroad CLI:

```
gumroad products unpublish A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "product": {
    "custom_permalink": null,
    "custom_receipt": null, # Deprecated, use custom_receipt_text
    "custom_receipt_text": "Thanks for your order!",
    "custom_view_content_button_text": "Open it",
    "custom_summary": "You'll get one PSD file.",
    "custom_fields": [],
    "additional_details": [{ "name": "Format", "value": "PSD" }, { "name": "Pages", "value": "12" }],
    "customizable_price": null,
    "description": "I made this for fun.",
    "deleted": false,
    "max_purchase_count": null,
    "name": "Pencil Icon PSD",
    "preview_url": null,
    "require_shipping": false,
    "subscription_duration": null,
    "published": false,
    "url": null, # Deprecated, always null
    "id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "price": 100,
    "currency": "usd",
    "short_url": "https://sahil.gumroad.com/l/pencil",
    "thumbnail_url": "https://public-files.gumroad.com/variants/72iaezqqthnj1350mdc618namqki/f2f9c6fc18a80b8bafa38f3562360c0e42507f1c0052dcb708593f7efa3bdab8",
    "tags": ["pencil", "icon"],
    "formatted_price": "$1",
    "file_info": {},
    "sales_count": 0, # available with the 'view_sales' or 'account' scope
    "sales_usd_cents": 0, # available with the 'view_sales' or 'account' scope
    "is_tiered_membership": true,
    "recurrences": ["monthly"], # if is_tiered_membership is true, renders list of available subscription durations; otherwise null
    "variants": [
      {
        "title": "Tier",
        "options": [
          {
            "name": "First Tier",
            "price_difference": 0, # 0 for tiered membership options; non-zero for non-membership options with a price bump
            "is_pay_what_you_want": false,
            "recurrence_prices": { # present for membership products; otherwise null
              "monthly": {
                "price_cents": 300,
                "suggested_price_cents": null # may return number if is_pay_what_you_want is true
              }
            }
          }
        ]
      }
    ]
  }
}
```
