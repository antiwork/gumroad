# Gumroad API: Workflows

### GET /workflows

Retrieve the seller's active workflows in newest-first order. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/workflows
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **workflows** *(array)* — Array of workflow objects
  - **id** *(string)* — Unique identifier for the workflow
  - **name** *(string)* — Workflow name
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"
  - **trigger** *(string | null)* — Trigger override, "member_cancellation" or null for the default audience trigger
  - **product_id** *(string | null)* — Target product ID, if any
  - **variant_id** *(string | null)* — Target variant ID, if any
  - **state** *(string)* — Current state, either "draft" or "published"
  - **published_at** *(string | null)* — Timestamp when the workflow was published
  - **first_published_at** *(string | null)* — Timestamp when the workflow was first published
  - **send_to_past_customers** *(boolean)* — Whether new steps also send to prior eligible recipients
  - **emails_count** *(number)* — Number of active email steps
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product permalinks that recipients must have bought
    - **not_bought_products** *(array)* — Product permalinks that recipients must not have bought
    - **bought_variants** *(array)* — Variant IDs that recipients must have bought
    - **not_bought_variants** *(array)* — Variant IDs that recipients must not have bought
    - **paid_more_than** *(string)* — Minimum purchase amount in the seller's currency
    - **paid_less_than** *(string)* — Maximum purchase amount in the seller's currency
    - **created_after** *(string)* — Earliest purchase or signup date
    - **created_before** *(string)* — Latest purchase or signup date
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether recipients with canceled subscriptions are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **affiliate_products** *(array)* — Product permalinks that recipients must promote as affiliates
  - **created_at** *(string)* — ISO 8601 timestamp of when the workflow was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the workflow was last updated

cURL example:

```
curl https://api.gumroad.com/v2/workflows \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "workflows": [{
    "id": "0ssD7B0cF6B5XQd3J7lY2A==",
    "name": "Customer onboarding",
    "audience_type": "product",
    "trigger": null,
    "product_id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "variant_id": null,
    "state": "published",
    "published_at": "2026-07-10T12:00:00.000Z",
    "first_published_at": "2026-07-10T12:00:00.000Z",
    "send_to_past_customers": true,
    "emails_count": 2,
    "filters": {
      "paid_more_than": "20"
    },
    "created_at": "2026-07-10T11:45:00.000Z",
    "updated_at": "2026-07-10T12:00:00.000Z"
  }]
}
```

### GET /workflows/:id

Retrieve one active workflow with its email steps and delivery statistics. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/workflows/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **workflow** *(object)* — The workflow object with its email steps
  - **id** *(string)* — Unique identifier for the workflow
  - **name** *(string)* — Workflow name
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"
  - **trigger** *(string | null)* — Trigger override, "member_cancellation" or null for the default audience trigger
  - **product_id** *(string | null)* — Target product ID, if any
  - **variant_id** *(string | null)* — Target variant ID, if any
  - **state** *(string)* — Current state, either "draft" or "published"
  - **published_at** *(string | null)* — Timestamp when the workflow was published
  - **first_published_at** *(string | null)* — Timestamp when the workflow was first published
  - **send_to_past_customers** *(boolean)* — Whether new steps also send to prior eligible recipients
  - **emails_count** *(number)* — Number of active email steps
  - **filters** *(object)* — Active audience filters; omitted filters do not restrict the audience
    - **bought_products** *(array)* — Product permalinks that recipients must have bought
    - **not_bought_products** *(array)* — Product permalinks that recipients must not have bought
    - **bought_variants** *(array)* — Variant IDs that recipients must have bought
    - **not_bought_variants** *(array)* — Variant IDs that recipients must not have bought
    - **paid_more_than** *(string)* — Minimum purchase amount in the seller's currency
    - **paid_less_than** *(string)* — Maximum purchase amount in the seller's currency
    - **created_after** *(string)* — Earliest purchase or signup date
    - **created_before** *(string)* — Latest purchase or signup date
    - **bought_from** *(string)* — Purchase country
    - **active_customers_only** *(boolean)* — Whether recipients with canceled subscriptions are excluded
    - **minimum_license_uses** *(number)* — Minimum number of license uses
    - **affiliate_products** *(array)* — Product permalinks that recipients must promote as affiliates
  - **created_at** *(string)* — ISO 8601 timestamp of when the workflow was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the workflow was last updated
  - **emails** *(array)* — Active email steps ordered by delay
    - **id** *(string)* — Unique identifier for the workflow email
    - **subject** *(string | null)* — Subject line
    - **message** *(string | null)* — HTML body
    - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"
    - **product_id** *(string | null)* — Target product ID, if any
    - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
    - **published_at** *(string | null)* — Timestamp when the email was published
    - **send_emails** *(boolean)* — Whether this step sends an email
    - **delay** *(object)* — Delay after the workflow trigger
      - **amount** *(number)* — Delay amount
      - **unit** *(string)* — Delay unit, one of "hour", "day", "week", or "month"
    - **sent_count** *(number)* — Number of emails sent for this step
    - **open_count** *(number)* — Number of unique opens for this step
    - **open_rate** *(number | null)* — Unique opens as a percentage of sent emails; null before any emails are sent
    - **click_count** *(number)* — Number of unique clicks for this step
    - **click_rate** *(number | null)* — Unique clicks as a percentage of sent emails; null before any emails are sent
    - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
    - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/workflows/0ssD7B0cF6B5XQd3J7lY2A== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "workflow": {
    "id": "0ssD7B0cF6B5XQd3J7lY2A==",
    "name": "Customer onboarding",
    "audience_type": "product",
    "trigger": null,
    "product_id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "variant_id": null,
    "state": "published",
    "published_at": "2026-07-10T12:00:00.000Z",
    "first_published_at": "2026-07-10T12:00:00.000Z",
    "send_to_past_customers": true,
    "emails_count": 2,
    "filters": {
      "paid_more_than": "20"
    },
    "created_at": "2026-07-10T11:45:00.000Z",
    "updated_at": "2026-07-10T12:00:00.000Z",
    "emails": [{
      "id": "bfi_30HLgGWL8H2wo_Gzlg==",
      "subject": "Welcome",
      "message": "<p>Thanks for joining.</p>",
      "audience_type": "product",
      "product_id": "A-m3CDDC5dlrSdKZp0RFhA==",
      "state": "published",
      "published_at": "2026-07-10T12:00:00.000Z",
      "send_emails": true,
      "delay": {
        "amount": 1,
        "unit": "day"
      },
      "sent_count": 100,
      "open_count": 42,
      "open_rate": 42.0,
      "click_count": 8,
      "click_rate": 8.0,
      "created_at": "2026-07-10T11:50:00.000Z",
      "updated_at": "2026-07-10T12:00:00.000Z"
    }]
  }
}
```

### POST /workflows/:workflow_id/emails

Add one email step without changing the workflow publication state. The new step inherits the workflow state. A published workflow schedules eligible past recipients when send_to_past_customers is true. Abandoned cart workflows do not support added steps. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/workflows/:workflow_id/emails
```

#### Parameters:

- **subject** Non-empty email subject line
- **body** HTML email body
- **delay_amount** Non-negative integer delay. The total delay cannot exceed 2,147,483,647 seconds.
- **delay_unit** One of "hour", "day", "week", or "month"

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The created or updated workflow email
  - **id** *(string)* — Unique identifier for the workflow email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"
  - **product_id** *(string | null)* — Target product ID, if any
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **send_emails** *(boolean)* — Whether this step sends an email
  - **delay** *(object)* — Delay after the workflow trigger
    - **amount** *(number)* — Delay amount
    - **unit** *(string)* — Delay unit, one of "hour", "day", "week", or "month"
  - **sent_count** *(number)* — Number of emails sent for this step
  - **open_count** *(number | null)* — Number of unique opens for this step; null because write responses do not compute analytics
  - **open_rate** *(number | null)* — Unique open rate; null because write responses do not compute analytics
  - **click_count** *(number | null)* — Number of unique clicks for this step; null because write responses do not compute analytics
  - **click_rate** *(number | null)* — Unique click rate; null because write responses do not compute analytics
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/workflows/0ssD7B0cF6B5XQd3J7lY2A==/emails \
  -d "access_token=ACCESS_TOKEN" \
  -d "subject=Week four" \
  -d "body=<p>Keep going.</p>" \
  -d "delay_amount=4" \
  -d "delay_unit=week" \
  -X POST
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Week four",
    "message": "<p>Keep going.</p>",
    "audience_type": "product",
    "product_id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "state": "published",
    "published_at": "2026-08-06T12:00:00.000Z",
    "send_emails": true,
    "delay": { "amount": 4, "unit": "week" },
    "sent_count": 0,
    "open_count": null,
    "open_rate": null,
    "click_count": null,
    "click_rate": null,
    "created_at": "2026-08-06T12:00:00.000Z",
    "updated_at": "2026-08-06T12:00:00.000Z"
  }
}
```

### PUT /workflows/:workflow_id/emails/:email_id

Update one email step without changing the workflow publication state. Omitted fields stay unchanged. Supply at least one write parameter. Supply delay_amount and delay_unit together. A delay change can reschedule recipients. Abandoned cart workflows allow subject and body changes, but not delay changes. Requires the edit_emails or account scope.

```
https://api.gumroad.com/v2/workflows/:workflow_id/emails/:email_id
```

#### Parameters:

- **subject** (optional) Non-empty email subject line
- **body** (optional) HTML email body
- **delay_amount** (optional) Non-negative integer delay; requires delay_unit. The total delay cannot exceed 2,147,483,647 seconds.
- **delay_unit** (optional) One of "hour", "day", "week", or "month"; requires delay_amount

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **email** *(object)* — The created or updated workflow email
  - **id** *(string)* — Unique identifier for the workflow email
  - **subject** *(string | null)* — Subject line
  - **message** *(string | null)* — HTML body
  - **audience_type** *(string)* — Audience type, one of "audience", "seller", "follower", "product", "variant", "affiliate", or "abandoned_cart"
  - **product_id** *(string | null)* — Target product ID, if any
  - **state** *(string)* — Current state, one of "draft", "scheduled", or "published"
  - **published_at** *(string | null)* — Timestamp when the email was published
  - **send_emails** *(boolean)* — Whether this step sends an email
  - **delay** *(object)* — Delay after the workflow trigger
    - **amount** *(number)* — Delay amount
    - **unit** *(string)* — Delay unit, one of "hour", "day", "week", or "month"
  - **sent_count** *(number)* — Number of emails sent for this step
  - **open_count** *(number | null)* — Number of unique opens for this step; null because write responses do not compute analytics
  - **open_rate** *(number | null)* — Unique open rate; null because write responses do not compute analytics
  - **click_count** *(number | null)* — Number of unique clicks for this step; null because write responses do not compute analytics
  - **click_rate** *(number | null)* — Unique click rate; null because write responses do not compute analytics
  - **created_at** *(string)* — ISO 8601 timestamp of when the email was created
  - **updated_at** *(string)* — ISO 8601 timestamp of when the email was last updated

cURL example:

```
curl https://api.gumroad.com/v2/workflows/0ssD7B0cF6B5XQd3J7lY2A==/emails/bfi_30HLgGWL8H2wo_Gzlg== \
  -d "access_token=ACCESS_TOKEN" \
  -d "body=<p>Updated copy.</p>" \
  -X PUT
```

Example response:

```
{
  "success": true,
  "email": {
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "subject": "Week four",
    "message": "<p>Updated copy.</p>",
    "audience_type": "product",
    "product_id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "state": "published",
    "published_at": "2026-08-06T12:00:00.000Z",
    "send_emails": true,
    "delay": { "amount": 4, "unit": "week" },
    "sent_count": 24,
    "open_count": null,
    "open_rate": null,
    "click_count": null,
    "click_rate": null,
    "created_at": "2026-08-06T12:00:00.000Z",
    "updated_at": "2026-08-07T12:00:00.000Z"
  }
}
```
