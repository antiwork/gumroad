# Gumroad API: Public profile

### GET /:username.json

Retrieve a creator's public profile — no authentication required. Returns the creator's display information (name, bio, avatar, social links) along with products visible in their public profile product sections. Append `.json` to any creator profile URL. Never exposes seller-private fields such as email, balance, or tax information.

```
https://[username].gumroad.com/.json
```

#### Response fields

- **api_version** *(number)* — The schema version of this public payload
- **id** *(string)* — The creator's unique external ID
- **username** *(string)* — The creator's username (their profile subdomain)
- **name** *(string)* — The creator's display name (falls back to username)
- **bio** *(string)* — The creator's profile bio, if set; otherwise null
- **avatar_url** *(string)* — The creator's avatar image URL
- **profile_url** *(string)* — The full public profile URL
- **subdomain** *(string)* — The creator's profile subdomain
- **twitter_handle** *(string)* — The creator's Twitter/X handle, if set
- **is_verified** *(boolean)* — Whether the creator is verified
- **products** *(array)* — Up to 100 products visible in the creator's public profile product sections, using the section order and filters. Product ratings include count, average, and a five-item percentages array ordered from 1 star through 5 stars.

cURL example:

```
curl https://sahil.gumroad.com/.json \
  -X GET
```

Example response:

```
{
  "api_version": 1,
  "id": "G_-mnBf9b1j9A7a4ub4nFQ==",
  "username": "sahil",
  "name": "Sahil",
  "bio": "I make tools for creators.",
  "avatar_url": "https://public-files.gumroad.com/user/abc/avatar",
  "profile_url": "https://sahil.gumroad.com",
  "subdomain": "sahil.gumroad.com",
  "twitter_handle": "shl",
  "is_verified": true,
  "products": [
    {
      "id": "A-m3CDDC5dlrSdKZp0RFhA==",
      "permalink": "pencil",
      "name": "Pencil Icon PSD",
      "native_type": "digital",
      "url": "https://sahil.gumroad.com/l/pencil",
      "thumbnail_url": "https://public-files.gumroad.com/variants/abc/def",
      "price_cents": 100,
      "currency_code": "usd",
      "price_formatted": "$1",
      "is_pay_what_you_want": false,
      "is_recurring_billing": false,
      "ratings": { "count": 12, "average": 4.5, "percentages": [0, 0, 8, 34, 58] },
      "sales_count": null
    }
  ]
}
```
