# Gumroad API: Earnings

### GET /earnings

Retrieves an annual earnings breakdown for the authenticated user, matching the totals reported in the Tax Center. Available with the 'view_tax_data' scope. Only available to US-based sellers with the tax center enabled. Fully refunded sales are excluded from every aggregate.

```
https://api.gumroad.com/v2/earnings
```

#### Parameters:

- **year** (required) - A 4-digit tax year. Returns 404 if the year is outside the seller's available range (account-creation year through the previous calendar year).

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **year** *(integer)* — The tax year the earnings cover
- **currency** *(string)* — Always "usd"
- **gross_cents** *(integer)* — Gross earnings in cents, summed across all successful non-refunded sales
- **fees_cents** *(integer)* — Gumroad fees in cents
- **taxes_cents** *(integer)* — Gumroad-collected and seller-collected taxes in cents
- **affiliate_credit_cents** *(integer)* — Affiliate credit in cents
- **net_cents** *(integer)* — gross_cents - fees_cents - taxes_cents - affiliate_credit_cents

cURL example:

```
curl https://api.gumroad.com/v2/earnings \
  -d "access_token=ACCESS_TOKEN" \
  -d "year=2025" \
  -X GET
```

Example response:

```
{
  "success": true,
  "year": 2025,
  "currency": "usd",
  "gross_cents": 123456,
  "fees_cents": 12345,
  "taxes_cents": 678,
  "affiliate_credit_cents": 0,
  "net_cents": 110433
}
```
