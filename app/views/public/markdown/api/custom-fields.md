# Gumroad API: Custom fields

### GET /products/:product_id/custom_fields

Retrieve all of the existing custom fields for a product.

```
https://api.gumroad.com/v2/products/:product_id/custom_fields
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **custom_fields** *(array)* — Array of custom field objects
  - **id** *(string)* — Unique identifier for the custom field
  - **type** *(string)* — Field type (e.g. "text", "terms")
  - **name** *(string)* — Name of the custom field
  - **required** *(boolean)* — Whether this field is required
  - **global** *(boolean)* — Whether this field applies globally
  - **collect_per_product** *(boolean)* — Whether this field is collected per product
  - **products** *(array)* — Array of product IDs this field is associated with

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/custom_fields \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad custom-fields list --product A-m3CDDC5dlrSdKZp0RFhA==
```

Example response:

```
{
  "success": true,
  "custom_fields": [{
    "name": "phone number",
    "required": "false"
  }, {...}, {...}]
}
```

### POST /products/:product_id/custom_fields

Create a new custom field for a product.

```
https://api.gumroad.com/v2/products/:product_id/custom_fields
```

#### Parameters:

- **variant**
- **name**
- **required** (true or false)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **custom_field** *(object)* — The custom field object
  - **id** *(string)* — Unique identifier for the custom field
  - **type** *(string)* — Field type (e.g. "text", "terms")
  - **name** *(string)* — Name of the custom field
  - **required** *(boolean)* — Whether this field is required
  - **global** *(boolean)* — Whether this field applies globally
  - **collect_per_product** *(boolean)* — Whether this field is collected per product
  - **products** *(array)* — Array of product IDs this field is associated with

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/custom_fields \
  -d "access_token=ACCESS_TOKEN" \
  -d "name=phone number" \
  -d "required=true" \
  -X POST
```

Gumroad CLI:

```
gumroad custom-fields create --product A-m3CDDC5dlrSdKZp0RFhA== \
  --name "phone number" \
  --required
```

Example response:

```
{
  "success": true,
  "custom_field": {
    "name": "phone number",
    "required": "false"
  }
}
```

### PUT /products/:product_id/custom_fields/:name

Edit an existing product's custom field.

```
https://api.gumroad.com/v2/products/:product_id/custom_fields/:name
```

#### Parameters:

- **variant**
- **required** (true or false)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **custom_field** *(object)* — The custom field object
  - **id** *(string)* — Unique identifier for the custom field
  - **type** *(string)* — Field type (e.g. "text", "terms")
  - **name** *(string)* — Name of the custom field
  - **required** *(boolean)* — Whether this field is required
  - **global** *(boolean)* — Whether this field applies globally
  - **collect_per_product** *(boolean)* — Whether this field is collected per product
  - **products** *(array)* — Array of product IDs this field is associated with

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/custom_fields/phone%20number \
  -d "access_token=ACCESS_TOKEN" \
  -d "required=false" \
  -d "name=phone number" \
  -X PUT
```

Gumroad CLI:

```
gumroad custom-fields update --product A-m3CDDC5dlrSdKZp0RFhA== \
  --name "phone number" \
  --required=false
```

Example response:

```
{
  "success": true,
  "custom_field": {
    "name": "phone number",
    "required": "false"
  }
}
```

### DELETE /products/:product_id/custom_fields/:name

Permanently delete a product's custom field.

```
https://api.gumroad.com/v2/products/:product_id/custom_fields/:name
```

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/custom_fields/phone%20number \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad custom-fields delete --product A-m3CDDC5dlrSdKZp0RFhA== \
  --name "phone number"
```

Example response:

```
{
  "success": true,
  "message": "The custom_field has been deleted successfully."
}
```
