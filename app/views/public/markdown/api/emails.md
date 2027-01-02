# Gumroad API: Emails

### GET /emails

Retrieve the seller's audience emails. Use type to filter by published, scheduled, or draft emails. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails
```

#### Parameters:

- **type** (optional, "published", "scheduled", or "draft")
- **page_key** (optional) Cursor returned by the previous page

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **emails** *(array)* — Array of email objects
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated
- **next_page_key** *(string)* — Cursor for the next page (present when more results exist)
- **next_page_url** *(string)* — URL for the next page (present when more results exist)

cURL example:

```
curl https://api.gumroad.com/v2/emails \
  -d "access_token=ACCESS_TOKEN" \
  -d "type=draft" \
  -X GET
```

Gumroad CLI:

```
gumroad emails list --type draft
```

Example response:

```
{
  "success": true,
  "emails": [{
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "draft",
    "published_at": null,
    "scheduled_at": null,
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {},
    "audience_count": null,
    "recipients_count": null,
    "url": null,
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:00:00.000Z"
  }]
}
```

### GET /emails/:id

Retrieve the details of a specific audience email. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails/:id
```

#### Parameters:

- **include_audience_count** (optional, true) Return the estimated audience size in audience_count

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The email object
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/emails/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad emails view bfi_30HLgGWL8H2wo_Gzlg==
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "draft",
    "published_at": null,
    "scheduled_at": null,
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {},
    "audience_count": null,
    "recipients_count": null,
    "url": null,
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:00:00.000Z"
  }
}
```

### POST /emails

Create a draft audience email, or send it immediately by passing publish=true (or draft=false). Scheduling is done on an existing email via the schedule endpoint. Filters narrow the audience; a filter that is invalid or does not fit the audience returns an error and nothing is saved. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails
```

#### Parameters:

- **subject** Email subject line
- **body** HTML email body
- **audience** (optional, "all", "audience", "customers", "seller", "followers", "follower", or "product") Default: "audience"
- **product_id** Required when audience is product
- **link_id** Product permalink accepted when audience is product
- **publish** (optional, true to send immediately)
- **draft** (optional, false to send immediately)
- **send_emails** (optional, true or false) Whether to email the audience. Default: true
- **shown_on_profile** (optional, true or false) Whether to show the post on your profile. Only for audience all. Default: false
- **not_bought_products** (optional) Array of product IDs or permalinks. Excludes people who bought any of them
- **not_bought_variants** (optional) Array of variant IDs. Excludes people who bought any of them
- **bought_products** (optional) Array of product IDs or permalinks. Only people who bought at least one. For audience customers or followers
- **bought_variants** (optional) Array of variant IDs. Only people who bought at least one. With bought_products, a match on either is enough. For audience customers or followers
- **created_after** (optional, YYYY-MM-DD) Only people who bought or signed up on or after this date
- **created_before** (optional, YYYY-MM-DD) Only people who bought or signed up on or before this date
- **not_purchased_since** (optional, YYYY-MM-DD) Excludes people who bought on or after this date. For audience all or followers
- **waitlisted_products** (optional) Array of product IDs or permalinks. Only people on the waitlist of at least one. For audience followers
- **paid_more_than_cents** (optional) Minimum purchase price in US dollar cents. For audience customers or product
- **paid_less_than_cents** (optional) Maximum purchase price in US dollar cents. For audience customers or product
- **bought_from** (optional) Purchase country by English name, like United States. For audience customers or product
- **active_customers_only** (optional, true or false) Excludes canceled subscribers. For audience customers or product
- **minimum_license_uses** (optional) Minimum number of license uses. For audience customers or product
- **opened_post_id** (optional) ID of an email you sent. Only people who opened it. For audience customers or product
- **not_clicked_post_id** (optional) ID of an email you sent. Only people who did not click it. For audience customers or product
- **include_audience_count** (optional, true) Return the estimated audience size in audience_count

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The email object
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/emails \
  -d "access_token=ACCESS_TOKEN" \
  -d "subject=Launch update" \
  -d "body=<p>Hello, world!</p>" \
  -d "audience=all" \
  -d "not_bought_products[]=A-m3CDDC5dlrSdKZp0RFhA==" \
  -d "include_audience_count=true" \
  -X POST
```

Gumroad CLI:

```
gumroad emails create \
  --subject "Launch update" \
  --body ./email.html \
  --audience all
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "draft",
    "published_at": null,
    "scheduled_at": null,
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {
      "not_bought_products": ["A-m3CDDC5dlrSdKZp0RFhA=="]
    },
    "audience_count": 1250,
    "recipients_count": null,
    "url": null,
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:00:00.000Z"
  }
}
```

### POST /emails/:id/preview

Send a preview of an audience email to the seller's email address. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails/:id/preview
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The email object
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated
- **preview_url** *(string | null)* — Public post URL when published, otherwise the seller edit URL
- **message** *(string)* — Preview delivery message

cURL example:

```
curl https://api.gumroad.com/v2/emails/bfi_30HLgGWL8H2wo_Gzlg==/preview \
  -d "access_token=ACCESS_TOKEN" \
  -X POST
```

Gumroad CLI:

```
gumroad emails send-preview bfi_30HLgGWL8H2wo_Gzlg==
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "draft",
    "published_at": null,
    "scheduled_at": null,
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {},
    "audience_count": null,
    "recipients_count": null,
    "url": null,
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:00:00.000Z"
  },
  "preview_url": "https://gumroad.com/emails/bfi_30HLgGWL8H2wo_Gzlg==/edit?preview_post=true",
  "message": "A preview has been sent to your email."
}
```

### POST /emails/:id/send

Publish a draft audience email and send it to its audience. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails/:id/send
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The email object
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/emails/bfi_30HLgGWL8H2wo_Gzlg==/send \
  -d "access_token=ACCESS_TOKEN" \
  -X POST
```

Gumroad CLI:

```
gumroad emails send bfi_30HLgGWL8H2wo_Gzlg==
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "published",
    "published_at": "2026-06-17T12:15:00.000Z",
    "scheduled_at": null,
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {},
    "audience_count": null,
    "recipients_count": 0,
    "url": "https://seller.gumroad.com/p/launch-update",
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:15:00.000Z"
  }
}
```

### POST /emails/:id/schedule

Schedule a draft audience email to publish at a set time. Rescheduling an already-scheduled email replaces its publish time. Schedules only the email: the audience is fixed at publish, and sending eligibility is re-validated at send time. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails/:id/schedule
```

#### Parameters:

- **to_be_published_at** Schedule date and time in the seller's timezone (e.g. 2026-07-01 14:00)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The email object
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/emails/bfi_30HLgGWL8H2wo_Gzlg==/schedule \
  -d "access_token=ACCESS_TOKEN" \
  -d "to_be_published_at=2026-07-01 14:00" \
  -X POST
```

Gumroad CLI:

```
gumroad emails schedule bfi_30HLgGWL8H2wo_Gzlg== --to-be-published-at "2026-07-01 14:00"
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "scheduled",
    "published_at": null,
    "scheduled_at": "2026-07-01T18:00:00.000Z",
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {},
    "audience_count": null,
    "recipients_count": null,
    "url": null,
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:00:00.000Z"
  }
}
```

### POST /emails/:id/unschedule

Cancel a scheduled audience email and turn it back into a draft. The pending publish job is cancelled. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails/:id/unschedule
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The email object
  - **id** *(string)* — Unique identifier for the email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", or "product"
  - **product_id** *(string | null)* — Product ID for product-targeted emails, null otherwise
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **scheduled_at** *(string | null)* — Timestamp when the email is scheduled to publish
  - **send_emails** *(boolean)* — Whether this post sends emails to its audience
  - **shown_on_profile** *(boolean)* — Whether this post is shown on the seller profile
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product IDs; recipients bought at least one
    - **not_bought_products** *(array)* — Product IDs; recipients bought none of them
    - **bought_variants** *(array)* — Variant IDs; recipients bought at least one
    - **not_bought_variants** *(array)* — Variant IDs; recipients bought none of them
    - **waitlisted_products** *(array)* — Product IDs; recipients joined at least one waitlist
    - **paid_more_than_cents** *(number)* — Minimum purchase price in US dollar cents
    - **paid_less_than_cents** *(number)* — Maximum purchase price in US dollar cents
    - **created_after** *(string)* — Earliest purchase or signup date (YYYY-MM-DD)
    - **created_before** *(string)* — Latest purchase or signup date (YYYY-MM-DD)
    - **not_purchased_since** *(string)* — Date (YYYY-MM-DD); recipients bought nothing on or after it
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether canceled subscribers are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **opened_post_id** *(string)* — ID of an email that recipients opened
    - **not_clicked_post_id** *(string)* — ID of an email that recipients did not click
  - **audience_count** *(number | null)* — Estimated audience size. Pass include_audience_count=true to get it. Null if you do not ask for it or no estimate is available
  - **recipients_count** *(number | null)* — Delivered recipient count when available, null before publishing
  - **url** *(string | null)* — Public post URL when published, null otherwise
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/emails/bfi_30HLgGWL8H2wo_Gzlg==/unschedule \
  -d "access_token=ACCESS_TOKEN" \
  -X POST
```

Gumroad CLI:

```
gumroad emails unschedule bfi_30HLgGWL8H2wo_Gzlg==
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Launch update",
    "message": "<p>Hello, world!</p>",
    "audience_type": "audience",
    "product_id": null,
    "state": "draft",
    "published_at": null,
    "scheduled_at": null,
    "send_emails": true,
    "shown_on_profile": false,
    "filters": {},
    "audience_count": null,
    "recipients_count": null,
    "url": null,
    "created_at": "2026-06-17T12:00:00.000Z",
    "updated_at": "2026-06-17T12:00:00.000Z"
  }
}
```

### DELETE /emails/:id

Delete an audience email. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/emails/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **message** *(string)* — Deletion confirmation message

cURL example:

```
curl https://api.gumroad.com/v2/emails/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad emails delete bfi_30HLgGWL8H2wo_Gzlg==
```

Example response:

```
{
  "success": true,
  "message": "The email was deleted successfully."
}
```
