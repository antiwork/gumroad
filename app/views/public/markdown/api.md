# Gumroad API

## Command line

Prefer a terminal? The [Gumroad CLI](https://github.com/antiwork/gumroad-cli) wraps most endpoints below and is built for humans and AI agents alike.

Install with Homebrew:

```
brew install antiwork/cli/gumroad
```

Or run the install script:

```
curl -fsSL https://gumroad.com/install-cli.sh | bash
```

Most endpoints below show the matching `gumroad` invocation next to their cURL example. Run `gumroad <command> --help` for the full list of flags.

The Gumroad OAuth API is based around REST. We return JSON for every request, including errors.

To start using the API, you'll need to [register your OAuth application](https://gumroad.com/settings/advanced#application-form). Note: The [Verify License API endpoint](https://gumroad.com/api/licenses.md) does not require an OAuth application.

After creating an application, you'll be given a unique application id and application secret.

## Authentication

On the application page, choose Read only or Full access, then click Generate access token to get the token you will use with the API.

## Scopes

We've provided the following scopes that you may request when the user authorizes your application.

**account:** full access to most API endpoints. Endpoints with a narrower security boundary, such as media, refuse an account-only token and require the specific scope noted on the endpoint.

**view_profile:** read-only access to the user's public information and products.

**edit_profile:** write access to the user's profile name and bio.

**edit_products:** read/write access to the user's products and their variants, offer codes, custom fields, and files.

**edit_emails:** read/write access to the user's audience emails and read access to the user's workflows.

**view_sales:** read access to the user's products' sales information, including sales counts. This scope is also required in order to subscribe to the user's sales.

**view_payouts:** read access to the user's payouts information.

**view_tax_data:** read access to the user's tax forms (1099-K, 1099-MISC) and annual earnings summary.

**mark_sales_as_shipped:** write access to mark the user's products' sales as shipped.

**edit_sales:** write access to refund the user's products' sales, revoke or restore buyer access, and resend purchase receipts to customers.

**manage_memberships:** opens the page where a member changes the plan, seats or card of a membership, or cancels it. No other scope opens that page.

## Resources

Create an OAuth application - A getting started guide for creating an application with our API.

[omniauth-gumroad](http://rubygems.org/gems/omniauth-gumroad) - (Ruby) an OmniAuth strategy for Gumroad OAuth.

## More reading

If you're interested in learning more about OAuth, here are some links that might be useful:

- [OAuth 2 spec](http://tools.ietf.org/html/draft-ietf-oauth-v2-07)
- [Ruby OAuth2 library](https://github.com/intridea/oauth2)
- [Python OAuth2 library](https://github.com/dgouldin/python-oauth2)
- [PHP OAuth2 library](https://github.com/adoy/PHP-OAuth2)

## API Errors

Gumroad uses HTTP status codes to indicate the status of a request. Here's a run down on likely response codes.

**200 OK** everything worked as expected.

**400 Bad Request** you probably missed a required parameter.

**401 Unauthorized** you did not provide a valid access token.

**402 Request Failed** the parameters were valid but request failed.

**404 Not Found** the requested item doesn't exist.

**429 Too Many Requests** you exceeded the rate limit. Wait the number of seconds in the Retry-After header, then retry.

**500, 502, 503, 504 Server Error** something else went wrong on our end.

To help you further, we provide a JSON object that goes more in-depth about the problem that led to the failed request. Errors responses from the api will follow the following format.

```
{
  "success": false,
  "message": "The product could not be found."
}
```

When present, the message will describe the particular problem and suggestions on what went wrong.

Requests are rate limited per access token: 1500 requests per minute, and a request over that returns **429** with a **Retry-After** header giving the number of seconds to wait before retrying.

## API Methods

Gumroad's OAuth 2.0 API lets you see information about your products, as well as you can add, edit, and delete offer codes, variants, and custom fields. Finally, you can see a user's public information and subscribe to be notified of their sales.

## Endpoints

Each resource links to its parameters, response fields and examples.

### [Products](https://gumroad.com/api/products.md)

- `GET https://api.gumroad.com/v2/products` Retrieve all of the existing products for the authenticated user.
- `GET https://api.gumroad.com/v2/products/:id` Retrieve the details of a product.
- `POST https://api.gumroad.com/v2/products` Create a new product.
- `PUT https://api.gumroad.com/v2/products/:id` Update an existing product.
- `DELETE https://api.gumroad.com/v2/products/:id` Permanently delete a product.
- `PUT https://api.gumroad.com/v2/products/:id/enable` Enable an existing product.
- `PUT https://api.gumroad.com/v2/products/:id/disable` Disable an existing product.

### [Public product page](https://gumroad.com/api/public-product-page.md)

- `GET https://[seller].gumroad.com/l/:permalink.json` Retrieve the public, display data for a product page — no authentication required.

### [Reviews](https://gumroad.com/api/reviews.md)

- `GET https://api.gumroad.com/v2/products/:product_id/reviews` Retrieves the reviews shown on one of the authenticated user's product pages, newest first.

### [Categories](https://gumroad.com/api/categories.md)

- `GET https://api.gumroad.com/v2/categories` Retrieve the full product category list.

### [Files](https://gumroad.com/api/files.md)

- `POST https://api.gumroad.com/v2/files/presign` Start a multipart upload.
- `POST https://api.gumroad.com/v2/files/complete` Finalize the multipart upload started by /v2/files/presign.
- `POST https://api.gumroad.com/v2/files/abort` Cancel a multipart upload started by /v2/files/presign.

### [Covers](https://gumroad.com/api/covers.md)

- `POST https://api.gumroad.com/v2/products/:product_id/covers` Add a cover to a product from a publicly accessible URL.
- `DELETE https://api.gumroad.com/v2/products/:product_id/covers/:id` Delete a cover from a product.

### [Thumbnails](https://gumroad.com/api/thumbnails.md)

- `POST https://api.gumroad.com/v2/products/:product_id/thumbnail` Set a product thumbnail from a signed upload or publicly accessible image URL.
- `DELETE https://api.gumroad.com/v2/products/:product_id/thumbnail` Delete a product thumbnail.

### [Media library](https://gumroad.com/api/media.md)

- `GET https://api.gumroad.com/v2/media` Lists the files in the authenticated user's media library, newest first.
- `POST https://api.gumroad.com/v2/media` Uploads an image to the media library, either from a publicly reachable URL that Gumroad downloads for you or from a signed blob ID produced by a direct upload.
- `DELETE https://api.gumroad.com/v2/media/:id` Deletes a file from the media library.

### [Variant categories](https://gumroad.com/api/variant-categories.md)

- `POST https://api.gumroad.com/v2/products/:product_id/variant_categories` Create a new variant category on a product.
- `GET https://api.gumroad.com/v2/products/:product_id/variant_categories/:id` Retrieve the details of a variant category of a product.
- `PUT https://api.gumroad.com/v2/products/:product_id/variant_categories/:id` Edit a variant category of an existing product.
- `DELETE https://api.gumroad.com/v2/products/:product_id/variant_categories/:id` Permanently delete a variant category of a product.
- `GET https://api.gumroad.com/v2/products/:product_id/variant_categories` Retrieve all of the existing variant categories of a product.
- `POST https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants` Create a new variant of a product.
- `GET https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants/:id` Retrieve the details of a variant of a product.
- `PUT https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants/:id` Edit a variant of an existing product.
- `DELETE https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants/:id` Permanently delete a variant of a product.
- `GET https://api.gumroad.com/v2/products/:product_id/variant_categories/:variant_category_id/variants` Retrieve all of the existing variants in a variant category.

### [Offer codes](https://gumroad.com/api/offer-codes.md)

- `GET https://api.gumroad.com/v2/offer_codes` List all non-deleted offer codes in your store, including scheduled and expired codes.
- `GET https://api.gumroad.com/v2/offer_codes/:id` Read one of your store's offer codes by its ID.
- `PUT https://api.gumroad.com/v2/offer_codes/:id` Edit one of your store's offer codes.
- `GET https://api.gumroad.com/v2/products/:product_id/offer_codes` Retrieve the existing offer codes for a product.
- `GET https://api.gumroad.com/v2/products/:product_id/offer_codes/:id` Retrieve the details of a specific offer code of a product
- `POST https://api.gumroad.com/v2/products/:product_id/offer_codes` Create a new offer code for a product.
- `PUT https://api.gumroad.com/v2/products/:product_id/offer_codes/:id` Edit one of your store's offer codes.
- `DELETE https://api.gumroad.com/v2/products/:product_id/offer_codes/:id` Permanently delete a product's offer code.

### [Checkout links](https://gumroad.com/api/checkout-links.md)

- `POST https://api.gumroad.com/v2/checkout_links` Build a link that opens checkout with one or more of your products, in the versions and quantities you choose and with your discount codes applied.

### [UTM links](https://gumroad.com/api/utm-links.md)

- `GET https://api.gumroad.com/v2/utm_links` Retrieve the seller's UTM links, newest first, 100 per page.

### [Emails](https://gumroad.com/api/emails.md)

- `GET https://api.gumroad.com/v2/emails` Retrieve the seller's audience emails.
- `GET https://api.gumroad.com/v2/emails/:id` Retrieve the details of a specific audience email.
- `POST https://api.gumroad.com/v2/emails` Create a draft audience email, or send it immediately by passing publish=true (or draft=false).
- `POST https://api.gumroad.com/v2/emails/:id/preview` Send a preview of an audience email to the seller's email address.
- `POST https://api.gumroad.com/v2/emails/:id/send` Publish a draft audience email and send it to its audience.
- `POST https://api.gumroad.com/v2/emails/:id/schedule` Schedule a draft audience email to publish at a set time.
- `POST https://api.gumroad.com/v2/emails/:id/unschedule` Cancel a scheduled audience email and turn it back into a draft.
- `DELETE https://api.gumroad.com/v2/emails/:id` Delete an audience email.

### [Workflows](https://gumroad.com/api/workflows.md)

- `GET https://api.gumroad.com/v2/workflows` Retrieve the seller's active workflows in newest-first order.
- `GET https://api.gumroad.com/v2/workflows/:id` Retrieve one active workflow with its email steps and delivery statistics.
- `POST https://api.gumroad.com/v2/workflows/:workflow_id/emails` Add one email step without changing the workflow publication state.
- `PUT https://api.gumroad.com/v2/workflows/:workflow_id/emails/:email_id` Update one email step without changing the workflow publication state.

### [Custom fields](https://gumroad.com/api/custom-fields.md)

- `GET https://api.gumroad.com/v2/products/:product_id/custom_fields` Retrieve all of the existing custom fields for a product.
- `POST https://api.gumroad.com/v2/products/:product_id/custom_fields` Create a new custom field for a product.
- `PUT https://api.gumroad.com/v2/products/:product_id/custom_fields/:name` Edit an existing product's custom field.
- `DELETE https://api.gumroad.com/v2/products/:product_id/custom_fields/:name` Permanently delete a product's custom field.

### [User](https://gumroad.com/api/user.md)

- `GET https://api.gumroad.com/v2/user` Retrieve the user's data.
- `PUT https://api.gumroad.com/v2/user` Update the user's profile details and how their storefront appears in search results and link previews.
- `GET https://api.gumroad.com/v2/user/custom_html` Retrieve your profile's custom HTML landing page.
- `PUT https://api.gumroad.com/v2/user/custom_html` Publish or clear your profile's custom HTML landing page.
- `POST https://api.gumroad.com/v2/user/preview_custom_html` Sanitize profile HTML and return the result without saving.

### [Public profile](https://gumroad.com/api/public-profile.md)

- `GET https://[username].gumroad.com/.json` Retrieve a creator's public profile — no authentication required.

### [Refund policy](https://gumroad.com/api/refund-policy.md)

- `GET https://api.gumroad.com/v2/refund_policy` Retrieve the account-level refund policy.
- `PUT https://api.gumroad.com/v2/refund_policy` Update the account-level refund policy.

### [Resource subscriptions](https://gumroad.com/api/resource-subscriptions.md)

- `PUT {
  ...
  type: "upgrade",
  effective_as_of: "2021-02-23T16:31:44Z",
  old_plan: {
    tier: { id: "G_-mnBf9b1j9A7a4ub4nFQ==", name: "Basic tier" },
    recurrence: "monthly",
    price_cents: "1000",
    quantity: 1
  },
  new_plan: {
    tier: { id: "G_-mnBf9b1j9A7a4ub4nFQ==", name: "Basic tier" },
    recurrence: "yearly",
    price_cents: "12000",
    quantity: 2
  }
}` Subscribe to a resource.
- `GET https://api.gumroad.com/v2/resource_subscriptions` Show all active subscriptions of user for the input resource.
- `POST https://api.gumroad.com/v2/resource_subscriptions/:resource_subscription_id/test_event` Send a test event to a resource subscription's post_url.
- `DELETE https://api.gumroad.com/v2/resource_subscriptions/:resource_subscription_id` Unsubscribe from a resource.

### [Sales](https://gumroad.com/api/sales.md)

- `GET https://api.gumroad.com/v2/sales` Retrieves all of the successful sales by the authenticated user.
- `GET https://api.gumroad.com/v2/sales/:id` Retrieves the details of a sale by this user.
- `PUT https://api.gumroad.com/v2/sales/:id/mark_as_shipped` Marks a sale as shipped.
- `PUT https://api.gumroad.com/v2/sales/:id/refund` Refunds a sale.
- `PUT https://api.gumroad.com/v2/sales/:id/revoke_access` Revokes the buyer's access to a sale without refunding it.
- `PUT https://api.gumroad.com/v2/sales/:id/undo_revoke_access` Restores the buyer's access to a sale that was previously revoked.
- `POST https://api.gumroad.com/v2/sales/:id/resend_receipt` Resend the purchase receipt to the customer's email.

### [Subscribers](https://gumroad.com/api/subscribers.md)

- `GET https://api.gumroad.com/v2/products/:product_id/subscribers` Retrieves all of the active subscribers for one of the authenticated user's products.
- `GET https://api.gumroad.com/v2/subscribers/:id` Retrieves the details of a subscriber to this user's product.
- `POST https://api.gumroad.com/v2/subscribers/:id/manage_session` Creates a link to a page where a member can cancel or change their seats, plan, or card.

### [Licenses](https://gumroad.com/api/licenses.md)

- `POST https://api.gumroad.com/v2/licenses/verify` Verify a license
- `PUT https://api.gumroad.com/v2/licenses/enable` Enable a license
- `PUT https://api.gumroad.com/v2/licenses/disable` Disable a license
- `PUT https://api.gumroad.com/v2/licenses/decrement_uses_count` Decrement the uses count of a license
- `PUT https://api.gumroad.com/v2/licenses/rotate` Rotate a license key.

### [Payouts](https://gumroad.com/api/payouts.md)

- `GET https://api.gumroad.com/v2/payouts` Retrieves all of the payouts for the authenticated user.
- `GET https://api.gumroad.com/v2/payouts/:id` Retrieves the details of a specific payout by this user.
- `GET https://api.gumroad.com/v2/payouts/upcoming` Retrieves the details of upcoming payouts for this user.

### [Tax forms](https://gumroad.com/api/tax-forms.md)

- `GET https://api.gumroad.com/v2/tax_forms` Retrieves tax forms (1099-K, 1099-MISC) generated for the authenticated user.
- `GET https://api.gumroad.com/v2/tax_forms/:year/:tax_form_type/download` Downloads the PDF for a specific tax form.

### [Earnings](https://gumroad.com/api/earnings.md)

- `GET https://api.gumroad.com/v2/earnings` Retrieves an annual earnings breakdown for the authenticated user, matching the totals reported in the Tax Center.
