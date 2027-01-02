# Gumroad API: Categories

### GET /categories

Retrieve the full product category list. Use a category's path as the category parameter when creating or updating products.

```
https://api.gumroad.com/v2/categories
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **categories** *(array)* — Flat list of product categories
  - **id** *(number)* — Numeric category ID accepted by taxonomy_id
  - **name** *(string)* — Short category slug (e.g. "figma")
  - **label** *(string)* — Human-readable category label (e.g. "Figma")
  - **path** *(string)* — Full category path accepted by category (e.g. "design/ui-and-web/figma")
  - **parent_id** *(number | null)* — Numeric ID of the parent category; null for root categories

cURL example:

```
curl https://api.gumroad.com/v2/categories \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "categories": [
    {
      "id": 123,
      "name": "figma",
      "label": "Figma",
      "path": "design/ui-and-web/figma",
      "parent_id": 122
    }
  ]
}
```
