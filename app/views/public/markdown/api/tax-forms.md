# Gumroad API: Tax forms

### GET /tax_forms

Retrieves tax forms (1099-K, 1099-MISC) generated for the authenticated user. Available with the 'view_tax_data' scope. Only available to US-based sellers with the tax center enabled.

```
https://api.gumroad.com/v2/tax_forms
```

#### Parameters:

- **year** (optional) - A 4-digit tax year. When omitted, returns forms for every available year. Returns 404 if the year is outside the seller's available range (account-creation year through the previous calendar year).

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **tax_forms** *(array)* — Array of tax form objects
  - **tax_year** *(integer)* — The tax year the form covers
  - **tax_form_type** *(string)* — The form type. One of "us_1099_k" or "us_1099_misc".
  - **filed_at** *(string)* — ISO-8601 timestamp when Stripe filed the form with the IRS. Null if the form has not yet been filed.

cURL example:

```
curl https://api.gumroad.com/v2/tax_forms \
  -d "access_token=ACCESS_TOKEN" \
  -d "year=2025" \
  -X GET
```

Example response:

```
{
  "success": true,
  "tax_forms": [
    {
      "tax_year": 2025,
      "tax_form_type": "us_1099_k",
      "filed_at": "2026-01-31T00:00:00Z"
    },
    {
      "tax_year": 2025,
      "tax_form_type": "us_1099_misc",
      "filed_at": null
    }
  ]
}
```

### GET /tax_forms/:year/:tax_form_type/download

Downloads the PDF for a specific tax form. Available with the 'view_tax_data' scope. Response is the raw PDF on success (Content-Type: application/pdf, Content-Disposition: attachment); a JSON error envelope on failure.

```
https://api.gumroad.com/v2/tax_forms/:year/:tax_form_type/download
```

#### Parameters:

- **year** (required) - A 4-digit tax year.
- **tax_form_type** (required) - The form type. One of "us_1099_k" or "us_1099_misc".

cURL example:

```
curl https://api.gumroad.com/v2/tax_forms/2025/us_1099_k/download \
  -d "access_token=ACCESS_TOKEN" \
  -o tax-1099-k-2025.pdf \
  -X GET
```

Example error response (form not found):

```
{
  "success": false,
  "message": "Tax form not found."
}
```
