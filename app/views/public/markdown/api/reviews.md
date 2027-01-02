# Gumroad API: Reviews

### GET /products/:product_id/reviews

Retrieves the reviews shown on one of the authenticated user's product pages, newest first. Available with any read scope.

Only reviews that appear publicly are returned — a review is included when the buyer left a written message or an approved video. Star-only ratings with no message are counted in the product's `average_rating` but are not returned here.

```
https://api.gumroad.com/v2/products/:product_id/reviews
```

#### Parameters:

- **page_key** (optional) - A key representing a page of results. It is given in the response of the previous page as `next_page_key`. Up to 100 reviews are returned per page.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **next_page_url** *(string)* — URL for the next page of results (present when there is another page)
- **next_page_key** *(string)* — Key to pass as page_key for the next page (present when there is another page)
- **product_reviews** *(array)* — Array of review objects
  - **id** *(string)* — The review's unique external ID
  - **rating** *(number)* — The star rating, from 1 to 5
  - **message** *(string | null)* — The review text written by the buyer; null when the buyer left a video instead
  - **created_at** *(string)* — ISO 8601 timestamp of when the review was submitted
  - **purchase_id** *(string)* — External ID of the purchase being reviewed
  - **rater_name** *(string)* — The reviewer's display name or username, or 'Anonymous'. The checkout name is never used.
  - **response** *(object)* — The seller's public reply, with its own message and created_at; null when there is none

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/reviews \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "product_reviews": [
    {
      "id": "sJ8Yx3d6mUL1kQpVbHnZ2g==",
      "rating": 5,
      "message": "Exactly what I needed for my workflow.",
      "created_at": "2026-03-01T12:00:00Z",
      "purchase_id": "kL9nR2sTvW4xY7zA1bC3dE==",
      "rater_name": "Avery",
      "response": {
        "message": "Thank you!",
        "created_at": "2026-03-02T09:14:00Z"
      }
    }
  ]
}
```
