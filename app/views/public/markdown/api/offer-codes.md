# Gumroad API: Offer codes

### GET /offer_codes

List all non-deleted offer codes in your store, including scheduled and expired codes. This endpoint requires view_sales or edit_products.

```
https://api.gumroad.com/v2/offer_codes
```

Set auto_apply=true to find the current automatic sale, including one that excludes a product or uses another currency, without reading all codes. Results contain 10 codes per page, newest first. Pass next_page_key as page_key until the response has no next_page_key.

#### Parameters:

- **auto_apply** (optional) Filter by automatic application: true or false. Omit this field to list all codes.
- **page_key** (optional) The next_page_key from the previous response. Keep the same auto_apply filter.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_codes** *(array)* — The store's offer codes
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed
- **next_page_key** *(string)* — Cursor for the next page (present when more codes remain)
- **next_page_url** *(string)* — Relative URL for the next page (present when more codes remain)

### GET /offer_codes/:id

Read one of your store's offer codes by its ID. This endpoint requires view_sales or edit_products.

```
https://api.gumroad.com/v2/offer_codes/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_code** *(object)* — The offer code object
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed

### PUT /offer_codes/:id

Edit one of your store's offer codes. This endpoint requires edit_products.

```
https://api.gumroad.com/v2/offer_codes/:id
```

#### Parameters:

- **max_purchase_count** (optional)
- **minimum_amount_cents** (optional) Minimum order total in cents required for the offer code to apply
- **auto_apply** (optional, true or false) Apply a universal discount automatically on product pages and profile cards. Creation defaults to false.
- **sale_label** (optional) Plain text, up to 32 characters. Automatic sales display "Sale" when this field is blank. Disabling automatic application clears the label.
- **valid_at** (optional) Start time as an RFC 3339 timestamp with a time zone, such as 2026-11-27T00:00:00-05:00.
- **expires_at** (optional) End time in the same format. An end requires a start. The end must follow the start.

Automatic application requires a universal discount. Only one non-deleted discount per seller can have automatic application enabled, including scheduled and expired discounts. Disable the current automatic discount before enabling another. A product's own default discount takes priority while buyers can redeem it. Fixed discounts apply only to products with the same currency.

Omitted fields stay unchanged. Set a date to null in JSON, or an empty string in a form, to clear it. Clear both dates to remove the schedule. Set auto_apply to false to stop automatic application. Buyers can still redeem the code manually within its validity period. Update cannot change universal or the discount amount.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_code** *(object)* — The offer code object
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed

cURL example:

```
curl https://api.gumroad.com/v2/offer_codes/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -d "max_purchase_count=10" \
  -X PUT
```

Example response:

```
{
  "success": true,
  "offer_code": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "name": "1OFF",
    "amount_cents": 100,
    "max_purchase_count": 10,
    "universal": false,
    "auto_apply": false,
    "sale_label": null,
    "valid_at": null,
    "expires_at": null
  }
}
```

### GET /products/:product_id/offer_codes

Retrieve the existing offer codes for a product. Either amount_cents or percent_off will be returned depending if the offer code is a fixed amount off or a percentage off. A universal offer code is one that applies to all products.

```
https://api.gumroad.com/v2/products/:product_id/offer_codes
```

Results contain the product's own codes and the universal codes that apply to it, 10 codes per page, newest first. Pass next_page_key as page_key until the response has no next_page_key.

#### Parameters:

- **page_key** (optional) The next_page_key from the previous response.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_codes** *(array)* — Array of offer code objects
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed
- **next_page_key** *(string)* — Cursor for the next page (present when more codes remain)
- **next_page_url** *(string)* — Relative URL for the next page (present when more codes remain)

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/offer_codes \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad offer-codes list --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "offer_codes": [{
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "name": "1OFF",
    "amount_cents": 100,
    "max_purchase_count": null,
    "universal": false,
    "auto_apply": false,
    "sale_label": null,
    "valid_at": null,
    "expires_at": null,
    "times_used": 1
  }, {
    "id": "l5C1XQfr2TG3WXcGY7-r-g==",
    "name": "HALFOFF",
    "percent_off": 50,
    "max_purchase_count": null,
    "universal": false,
    "auto_apply": false,
    "sale_label": null,
    "valid_at": null,
    "expires_at": null,
    "times_used": 1
  }, {...}, {...}]
}
```

### GET /products/:product_id/offer_codes/:id

Retrieve the details of a specific offer code of a product

```
https://api.gumroad.com/v2/products/:product_id/offer_codes/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_code** *(object)* — The offer code object
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/offer_codes/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -d "name=1OFF" \
  -d "amount_cents=100" \
  -X GET
```

Gumroad CLI:

```
gumroad offer-codes view bfi_30HLgGWL8H2wo_Gzlg== \
  --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "offer_code": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "name": "1OFF",
    "amount_cents": 100,
    "max_purchase_count": null,
    "universal": false,
    "auto_apply": false,
    "sale_label": null,
    "valid_at": null,
    "expires_at": null,
    "times_used": 1
  }
}
```

### POST /products/:product_id/offer_codes

Create a new offer code for a product. Default offer code is in cents. A universal offer code is one that applies to all products.

```
https://api.gumroad.com/v2/products/:product_id/offer_codes
```

#### Parameters:

- **name** (the coupon code used at checkout)
- **amount_off**
- **offer_type** (optional, "cents" or "percent") Default: "cents"
- **max_purchase_count** (optional)
- **minimum_amount_cents** (optional) Minimum order total in cents required for the offer code to apply
- **universal** (optional, true or false) Default: false
- **auto_apply** (optional, true or false) Apply a universal discount automatically on product pages and profile cards. Creation defaults to false.
- **sale_label** (optional) Plain text, up to 32 characters. Automatic sales display "Sale" when this field is blank. Disabling automatic application clears the label.
- **valid_at** (optional) Start time as an RFC 3339 timestamp with a time zone, such as 2026-11-27T00:00:00-05:00.
- **expires_at** (optional) End time in the same format. An end requires a start. The end must follow the start.

Automatic application requires a universal discount. Only one non-deleted discount per seller can have automatic application enabled, including scheduled and expired discounts. Disable the current automatic discount before enabling another. A product's own default discount takes priority while buyers can redeem it. Fixed discounts apply only to products with the same currency.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_code** *(object)* — The offer code object
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/offer_codes \
  -d "access_token=ACCESS_TOKEN" \
  -d "name=1OFF" \
  -d "amount_off=100" \
  -d "offer_type=cents" \
  -X POST
```

Gumroad CLI:

```
gumroad offer-codes create --product A-m3CDDC5dlrSdKZp0RFhA== \
  --name 1OFF \
  --amount 1.00
```

Scheduled automatic sale:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/offer_codes \
  -d "access_token=ACCESS_TOKEN" \
  -d "name=BLACKFRIDAY30" \
  -d "offer_type=percent" \
  -d "amount_off=30" \
  -d "universal=true" \
  -d "auto_apply=true" \
  --data-urlencode "sale_label=Black Friday" \
  --data-urlencode "valid_at=2026-11-27T00:00:00-05:00" \
  --data-urlencode "expires_at=2026-12-01T00:00:00-05:00" \
  -X POST
```

Example response:

```
{
  "success": true,
  "offer_code": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "name": "1OFF",
    "amount_cents": 100,
    "max_purchase_count": null,
    "minimum_amount_cents": null,
    "universal": false,
    "auto_apply": false,
    "sale_label": null,
    "valid_at": null,
    "expires_at": null,
    "times_used": 1
  }
}
```

### PUT /products/:product_id/offer_codes/:id

Edit one of your store's offer codes. This endpoint requires edit_products.

```
https://api.gumroad.com/v2/products/:product_id/offer_codes/:id
```

#### Parameters:

- **max_purchase_count** (optional)
- **minimum_amount_cents** (optional) Minimum order total in cents required for the offer code to apply
- **auto_apply** (optional, true or false) Apply a universal discount automatically on product pages and profile cards. Creation defaults to false.
- **sale_label** (optional) Plain text, up to 32 characters. Automatic sales display "Sale" when this field is blank. Disabling automatic application clears the label.
- **valid_at** (optional) Start time as an RFC 3339 timestamp with a time zone, such as 2026-11-27T00:00:00-05:00.
- **expires_at** (optional) End time in the same format. An end requires a start. The end must follow the start.

Automatic application requires a universal discount. Only one non-deleted discount per seller can have automatic application enabled, including scheduled and expired discounts. Disable the current automatic discount before enabling another. A product's own default discount takes priority while buyers can redeem it. Fixed discounts apply only to products with the same currency.

Omitted fields stay unchanged. Set a date to null in JSON, or an empty string in a form, to clear it. Clear both dates to remove the schedule. Set auto_apply to false to stop automatic application. Buyers can still redeem the code manually within its validity period. Update cannot change universal or the discount amount.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **offer_code** *(object)* — The offer code object
  - **id** *(string)* — Unique identifier for the offer code
  - **name** *(string)* — Coupon code used at checkout
  - **amount_cents** *(number)* — Fixed discount amount in cents (present for fixed-amount offer codes)
  - **percent_off** *(number)* — Percentage discount (present for percentage offer codes)
  - **max_purchase_count** *(number | null)* — Maximum number of times this code can be used
  - **minimum_amount_cents** *(number | null)* — Minimum order total in cents required for the offer code to apply. null when there is no minimum.
  - **universal** *(boolean)* — Whether this code applies to all products
  - **currency_type** *(string | null)* — Currency for a fixed discount. Percentage discounts have no currency restriction.
  - **auto_apply** *(boolean)* — Whether this universal code applies automatically during its validity period
  - **sale_label** *(string | null)* — Label for the automatic sale. The storefront displays "Sale" when this field is null.
  - **valid_at** *(string | null)* — Start time as an RFC 3339 timestamp in UTC. null means no start limit.
  - **expires_at** *(string | null)* — End time as an RFC 3339 timestamp in UTC. null means no end limit.
  - **times_used** *(number)* — Number of times this code has been redeemed

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/offer_codes/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -d "max_purchase_count=10" \
  -X PUT
```

Gumroad CLI:

```
gumroad offer-codes update bfi_30HLgGWL8H2wo_Gzlg== \
  --product A-m3CDDC5dlrSdKZp0RFhA== \
  --max-purchase-count 10
```

Example response:

```
{
  "success": true,
  "offer_code": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "name": "1OFF",
    "amount_cents": 100,
    "max_purchase_count": 10,
    "universal": false,
    "auto_apply": false,
    "sale_label": null,
    "valid_at": null,
    "expires_at": null
  }
}
```

### DELETE /products/:product_id/offer_codes/:id

Permanently delete a product's offer code.

```
https://api.gumroad.com/v2/products/:product_id/offer_codes/:id
```

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/offer_codes/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad offer-codes delete bfi_30HLgGWL8H2wo_Gzlg== \
  --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "message": "The offer_code has been deleted successfully."
}
```
