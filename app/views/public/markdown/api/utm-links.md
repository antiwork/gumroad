# Gumroad API: UTM links

### GET /utm_links

Retrieve the seller's UTM links, newest first, 100 per page. Deleted links are not included; disabled links are. Requires the view_public scope.

```
https://api.gumroad.com/v2/utm_links
```

#### Parameters:

- **page_key** (optional) - A key representing a page of results. It is given in the response of the previous page as `next_page_key`.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **utm_links** *(array)* — Array of UTM link objects, at most 100
  - **id** *(string)* — Unique identifier for the UTM link
  - **title** *(string)* — Title of the link
  - **short_url** *(string)* — Short link that redirects to utm_url
  - **utm_url** *(string | null)* — Destination URL with the UTM parameters, or null if the destination is gone
  - **target_resource_type** *(string)* — One of "profile_page", "subscribe_page", "product_page", or "post_page"
  - **target_resource_id** *(string | null)* — ID of the product or post (null for profile and subscribe pages)
  - **utm_source** *(string)* — utm_source value
  - **utm_medium** *(string)* — utm_medium value
  - **utm_campaign** *(string)* — utm_campaign value
  - **utm_term** *(string | null)* — utm_term value
  - **utm_content** *(string | null)* — utm_content value
  - **enabled** *(boolean)* — False when the link is disabled
  - **total_clicks** *(number)* — Total clicks
  - **unique_clicks** *(number)* — Unique clicks
  - **created_at** *(string)* — Creation time
  - **updated_at** *(string)* — Last update time
- **next_page_key** *(string)* — Key to pass as page_key for the next page (present when more results exist)
- **next_page_url** *(string)* — URL for the next page of results (present when more results exist)

cURL example:

```
curl https://api.gumroad.com/v2/utm_links \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "next_page_key": "20261201120000123456-857093235",
  "next_page_url": "/v2/utm_links?page_key=20261201120000123456-857093235",
  "utm_links": [{
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "title": "Launch newsletter",
    "short_url": "https://gumroad.com/u/a1b2c3d4",
    "utm_url": "https://seller.gumroad.com/l/pen?utm_source=news&utm_medium=email&utm_campaign=launch",
    "target_resource_type": "product_page",
    "target_resource_id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "utm_source": "news",
    "utm_medium": "email",
    "utm_campaign": "launch",
    "utm_term": null,
    "utm_content": null,
    "enabled": true,
    "total_clicks": 42,
    "unique_clicks": 30,
    "created_at": "2026-12-01T12:00:00.123Z",
    "updated_at": "2026-12-01T12:00:00.123Z"
  }]
}
```
