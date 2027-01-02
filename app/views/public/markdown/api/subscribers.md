# Gumroad API: Subscribers

### GET /products/:product_id/subscribers

Retrieves all of the active subscribers for one of the authenticated user's products. Available with the 'view_sales' scope

A subscription is terminated if any of failed_at, ended_at, or cancelled_at timestamps are populated and are in the past.

A subscription's status can be one of: alive, payment_method_update_required, pending_cancellation, pending_failure, failed_payment, fixed_subscription_period_ended, cancelled.

```
https://api.gumroad.com/v2/products/:product_id/subscribers
```

#### Parameters:

- **email** (optional) - Filter subscribers by this email
- **paginated** (optional, default: "false") - Set to "true" to limit the number of subscribers returned to 100.
- **page_key** (optional) - A key representing a page of results. It is given in the paginated response of the previous page as `next_page_key`.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **next_page_url** *(string)* — URL for the next page of results (present when paginated)
- **next_page_key** *(string)* — Key to pass as page_key for the next page (present when paginated)
- **subscribers** *(array)* — Array of subscriber objects
  - **id** *(string)* — Unique identifier for the subscriber
  - **email** *(string)* — Email address associated with the subscription
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **user_id** *(string)* — Unique identifier of the subscriber's user account
  - **user_email** *(string)* — Email address of the subscriber's user account
  - **purchase_ids** *(array)* — Array of charge IDs belonging to this subscription
  - **created_at** *(string)* — ISO 8601 timestamp of when the subscription was created
  - **user_requested_cancellation_at** *(string | null)* — Timestamp when the user requested cancellation
  - **charge_occurrence_count** *(number | null)* — Number of charges made for this subscription
  - **quantity** *(number)* — Number of units, such as seats, that the subscription pays for
  - **recurrence** *(string)* — Subscription duration (e.g. "monthly", "quarterly", "biannually", "yearly", "every_two_years")
  - **cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled
  - **ended_at** *(string | null)* — Timestamp when the subscription ended
  - **failed_at** *(string | null)* — Timestamp of the last failed payment
  - **free_trial_ends_at** *(string | null)* — Timestamp when the free trial ends, if applicable
  - **license_key** *(string)* — License key for the subscription
  - **status** *(string)* — Subscription status: "alive", "payment_method_update_required", "pending_cancellation", "pending_failure", "failed_payment", "fixed_subscription_period_ended", or "cancelled"

cURL example:

```
curl https://api.gumroad.com/v2/products/0ssD7adjRklGBjS5cwlWPq==/subscribers \
  -d "access_token=ACCESS_TOKEN" \
  -d "paginated=true" \
  -d "email=calvin@gumroad.com" \
  -X GET
```

Gumroad CLI:

```
gumroad subscribers list --product 0ssD7adjRklGBjS5cwlWPq== \
  --email calvin@gumroad.com
```

Example response:

```
{
  "success":true,
  "next_page_url": "/v2/products/0ssD7adjRklGBjS5cwlWPq==/subscribers?page_key=20241004235318372406-857093235&email=calvin%40gumroad.com",
  "next_page_key": "20241004235318372406-857093235",
  "subscribers": [{
    "id": "P5ppE6H8XIjy2JSCgUhbAw==",
    "product_id": "0ssD7adjRklGBjS5cwlWPq==",
    "product_name":"Pencil Icon PSD",
    "user_id": "3523953790232",
    "user_email":"calvin@gumroad.com",
    "purchase_ids": [O4pjE6H8XNjy2JSCgKhbAw==],
    "created_at": "2015-06-30T17:38:04Z",
    "user_requested_cancellation_at": null,
    "charge_occurrence_count": null,
    "quantity": 5,
    "recurrence": "monthly",
    "cancelled_at": null,
    "ended_at": null,
    "failed_at": null,
    "free_trial_ends_at": null,
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "status": "alive"
  }]
}
```

### GET /subscribers/:id

Retrieves the details of a subscriber to this user's product. Available with the 'view_sales' scope.

```
https://api.gumroad.com/v2/subscribers/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **subscriber** *(object)* — The subscriber object
  - **id** *(string)* — Unique identifier for the subscriber
  - **email** *(string)* — Email address associated with the subscription
  - **product_id** *(string)* — Unique identifier of the product
  - **product_name** *(string)* — Name of the product
  - **user_id** *(string)* — Unique identifier of the subscriber's user account
  - **user_email** *(string)* — Email address of the subscriber's user account
  - **purchase_ids** *(array)* — Array of charge IDs belonging to this subscription
  - **created_at** *(string)* — ISO 8601 timestamp of when the subscription was created
  - **user_requested_cancellation_at** *(string | null)* — Timestamp when the user requested cancellation
  - **charge_occurrence_count** *(number | null)* — Number of charges made for this subscription
  - **quantity** *(number)* — Number of units, such as seats, that the subscription pays for
  - **recurrence** *(string)* — Subscription duration (e.g. "monthly", "quarterly", "biannually", "yearly", "every_two_years")
  - **cancelled_at** *(string | null)* — Timestamp when the subscription was cancelled
  - **ended_at** *(string | null)* — Timestamp when the subscription ended
  - **failed_at** *(string | null)* — Timestamp of the last failed payment
  - **free_trial_ends_at** *(string | null)* — Timestamp when the free trial ends, if applicable
  - **license_key** *(string)* — License key for the subscription
  - **status** *(string)* — Subscription status: "alive", "payment_method_update_required", "pending_cancellation", "pending_failure", "failed_payment", "fixed_subscription_period_ended", or "cancelled"
  - **scheduled_change** *(object | null)* — A change the subscriber made that starts with the next charge, such as a cheaper tier or a lower quantity. Null when there is none or the subscription is cancelled
    - **effective_as_of** *(string)* — ISO 8601 timestamp at which the change will go into effect
    - **tier** *(object | null)* — Tier after the change
      - **id** *(string)* — Unique identifier of the tier
      - **name** *(string)* — Name of the tier
    - **recurrence** *(string)* — Subscription duration after the change
    - **price_cents** *(number)* — Price of each charge after the change, in cents
    - **quantity** *(number)* — Number of units after the change

cURL example:

```
curl https://api.gumroad.com/v2/subscribers/P5ppE6H8XIjy2JSCgUhbAw== \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad subscribers view P5ppE6H8XIjy2JSCgUhbAw==
```

Example response:

```
{
  "success":true,
  "subscriber": {
    "id": "P5ppE6H8XIjy2JSCgUhbAw==",
    "product_id": "0ssD7adjRklGBjS5cwlWPq==",
    "product_name":"Pencil Icon PSD",
    "user_id": "3523953790232",
    "user_email":"calvin@gumroad.com",
    "purchase_ids": [O4pjE6H8XNjy2JSCgKhbAw==],
    "created_at": "2015-06-30T17:38:04Z",
    "user_requested_cancellation_at": null,
    "charge_occurrence_count": null,
    "quantity": 5,
    "recurrence": "monthly",
    "cancelled_at": null,
    "ended_at": null,
    "failed_at": null,
    "free_trial_ends_at": null,
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "status": "alive",
    "scheduled_change": {
      "effective_as_of": "2015-07-30T17:38:04Z",
      "tier": { "id": "G_-mnBf9b1j9A7a4ub4nFQ==", "name": "Basic tier" },
      "recurrence": "monthly",
      "price_cents": 3000,
      "quantity": 3
    }
  }
}
```

### POST /subscribers/:id/manage_session

Creates a link to a page where a member can cancel or change their seats, plan, or card. Use it for members who are signed in to your own app. Available with the 'manage_memberships' scope. An application created before December 31, 2026 doesn't have this scope: create a new one.

The link works for one hour. Only give it to the person who pays. We ask the member to confirm by email when a change makes the membership cost more. We do the same when a change restarts a membership that was canceled or whose payment failed. Nothing changes until they confirm.

You can also [show the page in an iframe](https://gumroad.com/help/article/44-build-gumroad-into-your-website#membership-on-your-website).

```
https://api.gumroad.com/v2/subscribers/:id/manage_session
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded. It is false when the membership has ended
- **manage_session** *(object)* — The link
  - **url** *(string)* — Address of the page
  - **expires_at** *(string)* — ISO 8601 timestamp of when the link stops working

cURL example:

```
curl https://api.gumroad.com/v2/subscribers/P5ppE6H8XIjy2JSCgUhbAw==/manage_session \
  -d "access_token=ACCESS_TOKEN" \
  -X POST
```

Example response:

```
{
  "success": true,
  "manage_session": {
    "url": "https://gumroad.com/subscriptions/P5ppE6H8XIjy2JSCgUhbAw==/manage?manage_session=MANAGE_SESSION",
    "expires_at": "2027-01-04T17:38:04Z"
  }
}
```
