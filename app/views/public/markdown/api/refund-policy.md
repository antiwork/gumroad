# Gumroad API: Refund policy

### GET /refund_policy

Retrieve the account-level refund policy.

```
https://api.gumroad.com/v2/refund_policy
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **refund_policy** *(object)* — The account-level refund policy
  - **refund_period** *(string)* — One of "none", "7", "14", "30", or "183"
  - **title** *(string)* — Display title derived from the refund period
  - **fine_print** *(string | null)* — Optional fine print, with HTML stripped
  - **in_effect** *(boolean)* — Whether this account-level refund policy is currently shown to buyers

cURL example:

```
curl https://api.gumroad.com/v2/refund_policy \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "refund_policy": {
    "refund_period": "30",
    "title": "30-day money back guarantee",
    "fine_print": "Refund requests are reviewed within 2 business days.",
    "in_effect": true
  }
}
```

### PUT /refund_policy

Update the account-level refund policy. Requires the edit_products scope. Updates are rejected when the account-level policy is not in effect for the seller; in that case, set product-level policies via the refund_period and refund_fine_print parameters on POST /v2/products and PUT /v2/products/:id.

```
https://api.gumroad.com/v2/refund_policy
```

#### Parameters:

- **refund_period** Required. One of "none", "7", "14", "30", or "183".
- **fine_print** Optional. Max 3000 characters. HTML is stripped. Send an empty value to clear it.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **refund_policy** *(object)* — The updated account-level refund policy
  - **refund_period** *(string)* — One of "none", "7", "14", "30", or "183"
  - **title** *(string)* — Display title derived from the refund period
  - **fine_print** *(string | null)* — Optional fine print, with HTML stripped
  - **in_effect** *(boolean)* — Whether this account-level refund policy is currently shown to buyers

cURL example:

```
curl https://api.gumroad.com/v2/refund_policy \
  -d "access_token=ACCESS_TOKEN" \
  -d "refund_period=30" \
  -d "fine_print=Refund requests are reviewed within 2 business days." \
  -X PUT
```

Example response:

```
{
  "success": true,
  "refund_policy": {
    "refund_period": "30",
    "title": "30-day money back guarantee",
    "fine_print": "Refund requests are reviewed within 2 business days.",
    "in_effect": true
  }
}
```
