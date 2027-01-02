# Gumroad API: Variant categories

### POST /products/:product_id/variant_categories

Create a new variant category on a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories
```

#### Parameters:

- **variant_category**
- **title**

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant_category** *(object)* — The variant category object
  - **id** *(string)* — Unique identifier for the variant category
  - **title** *(string)* — Title of the variant category

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories \
  -d "access_token=ACCESS_TOKEN" \
  -d "title=colors" \
  -X POST
```

Gumroad CLI:

```
gumroad variant-categories create --product A-m3CDDC5dlrSdKZp0RFhA== \
  --title colors
```

Example response:

```
{
  "success": true,
  "variant_category": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "title": "colors"
  }
}
```

### GET /products/:product_id/variant_categories/:id

Retrieve the details of a variant category of a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant_category** *(object)* — The variant category object
  - **id** *(string)* — Unique identifier for the variant category
  - **title** *(string)* — Title of the variant category

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad variant-categories view mN7CdHiwHaR9FlxKvF-n-g== \
  --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "variant_category": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "title": "colors"
  }
}
```

### PUT /products/:product_id/variant_categories/:id

Edit a variant category of an existing product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:id
```

#### Parameters:

- **variant_category**
- **title**

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant_category** *(object)* — The variant category object
  - **id** *(string)* — Unique identifier for the variant category
  - **title** *(string)* — Title of the variant category

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g== \
  -d "access_token=ACCESS_TOKEN" \
  -d "title=sizes" \
  -X PUT
```

Gumroad CLI:

```
gumroad variant-categories update mN7CdHiwHaR9FlxKvF-n-g== \
  --product A-m3CDDC5dlrSdKZp0RFhA== \
  --title sizes
```

Example response:

```
{
  "success": true,
  "variant_category": {
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "title": "colors"
  }
}
```

### DELETE /products/:product_id/variant_categories/:id

Permanently delete a variant category of a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:id
```

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g== \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad variant-categories delete mN7CdHiwHaR9FlxKvF-n-g== \
  --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "message": "The variant_category has been deleted successfully."
}
```

### GET /products/:product_id/variant_categories

Retrieve all of the existing variant categories of a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant_categories** *(array)* — Array of variant category objects
  - **id** *(string)* — Unique identifier for the variant category
  - **title** *(string)* — Title of the variant category

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad variant-categories list --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "variant_categories": [{
    "id": "mN7CdHiwHaR9FlxKvF-n-g==",
    "title": "colors"
  }, {...}, {...}]
}
```

### POST /products/:product_id/variant_categories/:variant_category_id/variants

Create a new variant of a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants
```

#### Parameters:

- **variant**
- **name**
- **price_difference_cents**
- **max_purchase_count** (optional)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant** *(object)* — The variant object
  - **id** *(string)* — Unique identifier for the variant
  - **name** *(string)* — Name of the variant
  - **description** *(string | null)* — Description of the variant
  - **price_difference_cents** *(number)* — Price difference from the base price in cents
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed for this variant

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g==/variants \
  -d "access_token=ACCESS_TOKEN" \
  -d "name=red" \
  -d "price_difference_cents=250"
```

Gumroad CLI:

```
gumroad variants create --product A-m3CDDC5dlrSdKZp0RFhA== \
  --category mN7CdHiwHaR9FlxKvF-n-g== \
  --name red \
  --price-difference 2.50
```

Example response:

```
{
  "success": true,
  "variant": {
    "id": "lSC1XVfr2TC3WoCGY7YrUg==",
    "max_purchase_count": null,
    "name": "red",
    "price_difference_cents": 100
  }
}
```

### GET /products/:product_id/variant_categories/:variant_category_id/variants/:id

Retrieve the details of a variant of a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant** *(object)* — The variant object
  - **id** *(string)* — Unique identifier for the variant
  - **name** *(string)* — Name of the variant
  - **description** *(string | null)* — Description of the variant
  - **price_difference_cents** *(number)* — Price difference from the base price in cents
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed for this variant

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g==/variants/kuaXCPHTmRuoK13rNGVbxg== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad variants view kuaXCPHTmRuoK13rNGVbxg== \
  --product A-m3CDDC5dlrSdKZp0RFhA== \
  --category mN7CdHiwHaR9FlxKvF-n-g==
```

Example response:

```
{
  "success": true,
  "variant": {
    "id": "lSC1XVfr2TC3WoCGY7YrUg==",
    "max_purchase_count": null,
    "name": "red",
    "price_difference_cents": 100
  }
}
```

### PUT /products/:product_id/variant_categories/:variant_category_id/variants/:id

Edit a variant of an existing product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants/:id
```

#### Parameters:

- **variant**
- **name**
- **price_difference_cents**
- **max_purchase_count** (optional)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variant** *(object)* — The variant object
  - **id** *(string)* — Unique identifier for the variant
  - **name** *(string)* — Name of the variant
  - **description** *(string | null)* — Description of the variant
  - **price_difference_cents** *(number)* — Price difference from the base price in cents
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed for this variant

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g==/variants/kuaXCPHTmRuoK13rNGVbxg== \
  -d "access_token=ACCESS_TOKEN" \
  -d "price_difference_cents=150" \
  -X PUT
```

Gumroad CLI:

```
gumroad variants update kuaXCPHTmRuoK13rNGVbxg== \
  --product A-m3CDDC5dlrSdKZp0RFhA== \
  --category mN7CdHiwHaR9FlxKvF-n-g== \
  --price-difference 1.50
```

Example response:

```
{
  "success": true,
  "variant": {
    "id": "lSC1XVfr2TC3WoCGY7YrUg==",
    "max_purchase_count": null,
    "name": "red",
    "price_difference_cents": 100
  }
}
```

### DELETE /products/:product_id/variant_categories/:variant_category_id/variants/:id

Permanently delete a variant of a product.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants/:id
```

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g==/variants/kuaXCPHTmRuoK13rNGVbxg== \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad variants delete kuaXCPHTmRuoK13rNGVbxg== \
  --product A-m3CDDC5dlrSdKZp0RFhA== \
  --category mN7CdHiwHaR9FlxKvF-n-g==
```

Example response:

```
{
  "success": true,
  "message": "The variant has been deleted successfully."
}
```

### GET /products/:product_id/variant_categories/:variant_category_id/variants

Retrieve all of the existing variants in a variant category.

```
https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **variants** *(array)* — Array of variant objects
  - **id** *(string)* — Unique identifier for the variant
  - **name** *(string)* — Name of the variant
  - **description** *(string | null)* — Description of the variant
  - **price_difference_cents** *(number)* — Price difference from the base price in cents
  - **max_purchase_count** *(number | null)* — Maximum number of purchases allowed for this variant

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/variant_categories/mN7CdHiwHaR9FlxKvF-n-g==/variants \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad variants list --product A-m3CDDC5dlrSdKZp0RFhA== \
  --category mN7CdHiwHaR9FlxKvF-n-g==
```

Example response:

```
{
  "success": true,
  "variants": [{
    "id": "lSC1XVfr2TC3WoCGY7YrUg==",
    "max_purchase_count": null,
    "name": "red",
    "price_difference_cents": 100
  }, {...}, {...}]
}
```
