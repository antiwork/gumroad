# Gumroad API: Checkout links

### POST /checkout_links

Build a link that opens checkout with one or more of your products, in the versions and quantities you choose and with your discount codes applied. Nothing is saved, so you can make a new link for every buyer. Requires the `view_public` scope.

```
https://api.gumroad.com/v2/checkout_links
```

#### Parameters:

- **products** - List of 1 to 50 products. Each one is a product ID or permalink, or an object with the fields below.
- **products[][product_id]** - Product ID or permalink
- **products[][variant_id]** (optional) - ID of a version or membership tier, from the [variants endpoints](https://gumroad.com/api/variant-categories.md). Defaults to the first one in stock. Coffee products require it, because it sets the amount.
- **products[][quantity]** (optional) - Defaults to 1
- **codes** (optional) - List of up to 10 discount codes. Each one must cover at least one of the products. If two codes cover the same product, the buyer gets the larger discount.
- **clear_cart** (optional, true or false, default false) - Pass true to remove everything else from the buyer's cart, including products from other creators
- **url_params** (optional) - Object of other parameters to add to the link. `email`, `full_name`, and `country` fill in the checkout form. Any names of your own come back as `url_params` in the sale ping. The request fails if you add a price, payment frequency, or rental.

The request fails with a message when a product can't be sold through the link, a version doesn't exist, or a code doesn't cover any of the products. Stock, and the dates and remaining uses of a code, are checked when the buyer opens the link.

You can't list products that are calls. Link to their product pages instead. The same product can be listed again only with a different `variant_id`, and a membership can be listed only once.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **url** *(string)* — The checkout link

cURL example:

```
curl https://api.gumroad.com/v2/checkout_links \
  -X POST \
  -H "Authorization: Bearer ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "products": [
      "A-m3CDDC5dlrSdKZp0RFhA==",
      {
        "product_id": "wPxqTnB4Lr2Yc8vKdE1sJg==",
        "variant_id": "bfi_30HLgGWL8H2wo_Gzlg==",
        "quantity": 2
      }
    ],
    "codes": ["SPRING"],
    "clear_cart": true,
    "url_params": { "email": "buyer@example.com", "source_id": "abc" }
  }'
```

Example response:

```
{
  "success": true,
  "url": "https://gumroad.com/checkout?product=pencil&option=&quantity=&product=poster&option=bfi_30HLgGWL8H2wo_Gzlg%3D%3D&quantity=2&code=SPRING&clear_cart=true&email=buyer%40example.com&source_id=abc"
}
```
