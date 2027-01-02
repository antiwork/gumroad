# Gumroad API: Thumbnails

### POST /products/:product_id/thumbnail

Set a product thumbnail from a signed upload or publicly accessible image URL. URL thumbnails are downloaded and stored by Gumroad, so the URL must be reachable over HTTP(S) and cannot be a private or pre-signed upload URL. Thumbnail images must be square, at least 600x600px, smaller than 5 MB, and in JPG, PNG, or GIF format. Requires the `edit_products` scope.

```
https://api.gumroad.com/v2/products/:product_id/thumbnail
```

#### Parameters:

- **signed_blob_id** (required unless url is provided; signed ID from a direct upload)
- **url** (required unless signed_blob_id is provided; a publicly accessible image URL)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **thumbnail** *(object | null)* — The product thumbnail; null after deletion
  - **url** *(string)* — CDN URL of the product thumbnail image
  - **guid** *(string)* — Unique identifier for the thumbnail

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/thumbnail \
  -d "access_token=ACCESS_TOKEN" \
  -d "url=https://example.com/thumbnail.png" \
  -X POST
```

Example response:

```
{
  "success": true,
  "thumbnail": {
    "url": "https://public-files.gumroad.com/variants/72iaezqqthnj1350mdc618namqki/f2f9c6fc18a80b8bafa38f3562360c0e42507f1c0052dcb708593f7efa3bdab8",
    "guid": "abc123"
  }
}
```

### DELETE /products/:product_id/thumbnail

Delete a product thumbnail. Requires the `edit_products` scope.

```
https://api.gumroad.com/v2/products/:product_id/thumbnail
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **thumbnail** *(object | null)* — The product thumbnail; null after deletion
  - **url** *(string)* — CDN URL of the product thumbnail image
  - **guid** *(string)* — Unique identifier for the thumbnail

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/thumbnail \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Example response:

```
{
  "success": true,
  "thumbnail": null
}
```
