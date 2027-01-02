# Gumroad API: Covers

### POST /products/:product_id/covers

Add a cover to a product from a publicly accessible URL. The server fetches the URL and stores a copy, so the URL must be reachable over HTTP(S) and cannot be a private or pre-signed upload URL. Accepts image (JPEG, PNG, GIF) and video URLs, as well as YouTube and Vimeo URLs. Requires the `edit_products` scope.

```
https://api.gumroad.com/v2/products/:product_id/covers
```

#### Parameters:

- **url** (required; a publicly accessible image/video URL, or a YouTube/Vimeo URL)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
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

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/covers \
  -d "access_token=ACCESS_TOKEN" \
  -d "url=https://www.youtube.com/watch?v=qKebcV1jv3A" \
  -X POST
```

Example response:

```
{
  "success": true,
  "covers": [{
    "id": "abc123",
    "url": "https://www.youtube.com/embed/qKebcV1jv3A?feature=oembed&enablejsapi=1",
    "original_url": "https://www.youtube.com/embed/qKebcV1jv3A?feature=oembed&enablejsapi=1",
    "thumbnail": "https://i.ytimg.com/vi/qKebcV1jv3A/hqdefault.jpg",
    "type": "oembed",
    "filetype": null,
    "width": 670,
    "height": 377,
    "native_width": 1280,
    "native_height": 720
  }],
  "main_cover_id": "abc123"
}
```

### DELETE /products/:product_id/covers/:id

Delete a cover from a product. Requires the `edit_products` scope.

```
https://api.gumroad.com/v2/products/:product_id/covers/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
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

cURL example:

```
curl https://api.gumroad.com/v2/products/A-m3CDDC5dlrSdKZp0RFhA==/covers/abc123 \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Example response:

```
{
  "success": true,
  "covers": [],
  "main_cover_id": null
}
```
