# Gumroad API: Resource subscriptions

### PUT /resource_subscriptions

Subscribe to a resource. Currently there are 10 supported resource names - "sale", "refund", "dispute", "dispute_won", "cancellation", "subscription_updated", "subscription_ended", "subscription_restarted", "access_revoked", and "access_restored".

- **sale** - When subscribed to this resource, you will be notified of the user's sales with an HTTP POST to your post_url. The format of the POST is described on the [Gumroad Ping](https://gumroad.com/ping) page.
- **refund** - When subscribed to this resource, you will be notified of refunds to the user's sales with an HTTP POST to your post_url. The format of the POST is same as described on the [Gumroad Ping](https://gumroad.com/ping) page.
- **dispute** - When subscribed to this resource, you will be notified of the disputes raised against user's sales with an HTTP POST to your post_url. The format of the POST is described on the [Gumroad Ping](https://gumroad.com/ping) page.
- **dispute_won** - When subscribed to this resource, you will be notified of the sale disputes won by the user with an HTTP POST to your post_url. The format of the POST is described on the [Gumroad Ping](https://gumroad.com/ping) page.
- **cancellation** - When subscribed to this resource, you will be notified of cancellations of the user's subscribers with an HTTP POST to your post_url.
- **subscription_updated** - When subscribed to this resource, you will be notified when subscriptions to the user's products have been upgraded or downgraded with an HTTP POST to your post_url. A subscription is "upgraded" when the subscriber switches to an equally or more expensive tier and/or subscription duration. It is "downgraded" when the subscriber switches to a less expensive tier and/or subscription duration. In the case of a downgrade, this change will take effect at the end of the current billing period. If the subscriber takes the downgrade back before then, you will be notified again, with type "upgrade": old_plan is the plan that will not start, new_plan is the plan they keep, and effective_as_of is when the downgrade would have taken effect. They are not charged for this. (Note: This currently applies only to tiered membership products, not to all subscription products.)
- **subscription_ended** - When subscribed to this resource, you will be notified when subscriptions to the user's products have ended with an HTTP POST to your post_url. These events include termination of a subscription due to: failed payment(s); cancellation; or a subscription of fixed duration ending. Notifications are sent at the time the subscription has officially ended, not, for example, at the time cancellation is requested.
- **subscription_restarted** - When subscribed to this resource, you will be notified when subscriptions to the user's products have been restarted with an HTTP POST to your post_url. A subscription is "restarted" when the subscriber restarts their subscription after previously terminating it.

In each POST request, Gumroad sends these parameters:

**subscription_id**: id of the subscription

**product_id**: id of the product

**product_name**: name of the product

**user_id**: user id of the subscriber

**user_email**: email address of the subscriber

**purchase_ids**: array of charge ids belonging to this subscription

**created_at**: timestamp when subscription was created

**charge_occurrence_count**: total number of charges before the subscription ends, or null if it renews until it is canceled

**recurrence**: subscription duration - monthly/quarterly/biannually/yearly/every_two_years

**free_trial_ends_at**: timestamp when free trial ends, if free trial is enabled for the membership

**custom_fields**: custom fields from the original purchase

**license_key**: license key from the original purchase

*For "cancellation" resource:*

**cancelled**: true if subscription has been cancelled, otherwise false

**cancelled_at**: timestamp at which subscription will be cancelled

**cancelled_by_admin**: true if subscription was been cancelled by admin, otherwise not present

**cancelled_by_buyer**: true if subscription was been cancelled by buyer, otherwise not present

**cancelled_by_seller**: true if subscription was been cancelled by seller, otherwise not present

**cancelled_due_to_payment_failures**: true if subscription was been cancelled automatically because of payment failure, otherwise not present

*For "subscription_updated" resource:*

**type**: "upgrade" or "downgrade"

**effective_as_of**: timestamp at which the change went or will go into effect

**old_plan**: tier, subscription duration, price, and quantity of the subscription before the change

**new_plan**: tier, subscription duration, price, and quantity of the subscription after the change

Example

```
{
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
}
```

*For "subscription_ended" resource:*

**ended_at**: timestamp at which the subscription ended

**ended_reason**: the reason for the subscription ending ("cancelled", "failed_payment", or "fixed_subscription_period_ended")

*For "subscription_restarted" resource:*

**restarted_at**: timestamp at which the subscription was restarted

- **access_revoked** and **access_restored** - When subscribed to these resources, you will be notified when a buyer's access to a sale is revoked or restored. The format of the POST is the same as described on the [Gumroad Ping](https://gumroad.com/ping) page, plus **access_revoked** (true or false). A refund does not send these events, so subscribe to "refund" as well.

*Testing:* refund, dispute and dispute_won events only fire from real charges. A test purchase of your own product creates no charge, so it cannot be refunded or disputed. To exercise any handler without moving money, use send a test event.

```
https://api.gumroad.com/v2/resource_subscriptions
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **resource_subscription** *(object)* — The resource subscription object
  - **id** *(string)* — Unique identifier for the resource subscription
  - **resource_name** *(string)* — Subscribed resource name (e.g. "sale", "refund", "dispute")
  - **post_url** *(string)* — URL where webhook notifications are sent

cURL example:

```
curl https://api.gumroad.com/v2/resource_subscriptions \
  -d "access_token=ACCESS_TOKEN" \
  -d "resource_name=sale" \
  -d "post_url=https://postatmebro.com" \
  -X PUT
```

Gumroad CLI:

```
gumroad webhooks create --resource sale \
  --url https://postatmebro.com
```

Example response:

```
{
  "success": true,
  "resource_subscription": {
    "id": "G_-mnBf9b1j9A7a4ub4nFQ==",
    "resource_name": "sale",
    "post_url": "https://postatmebro.com"
  }
}
```

### GET /resource_subscriptions

Show all active subscriptions of user for the input resource.

```
https://api.gumroad.com/v2/resource_subscriptions
```

#### Parameters:

- **resource_name** (string) - Currently there are 10 supported values - "sale", "refund", "dispute", "dispute_won", "cancellation", "subscription_updated", "subscription_ended", "subscription_restarted", "access_revoked", and "access_restored".

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **resource_subscriptions** *(array)* — Array of resource subscription objects
  - **id** *(string)* — Unique identifier for the resource subscription
  - **resource_name** *(string)* — Subscribed resource name (e.g. "sale", "refund", "dispute")
  - **post_url** *(string)* — URL where webhook notifications are sent

cURL example:

```
curl https://api.gumroad.com/v2/resource_subscriptions \
  -d "access_token=ACCESS_TOKEN" \
  -d "resource_name=sale" \
  -X GET
```

Gumroad CLI:

```
gumroad webhooks list --resource sale
```

Example response:

```
{
  "success": true,
  "resource_subscriptions": [{
    "id": "G_-mnBf9b1j9A7a4ub4nFQ==",
    "resource_name": "sale",
    "post_url": "https://postatmebro.com"
  }, {...}, {...}]
}
```

### POST /resource_subscriptions/:resource_subscription_id/test_event

Send a test event to a resource subscription's post_url. The payload uses the subscription's resource_name and is marked with `test: true`. It is built from your most recent matching event when one exists (source "last_event"), otherwise from sample data with the documented fields (source "sample"). It is a copy of the data only: no purchase, refund or dispute is created, and the sale is not changed. Only subscriptions created by the calling application can be tested.

```
https://api.gumroad.com/v2/resource_subscriptions/:resource_subscription_id/test_event
```

cURL example:

```
curl https://api.gumroad.com/v2/resource_subscriptions/G_-mnBf9b1j9A7a4ub4nFQ==/test_event \
  -d "access_token=ACCESS_TOKEN" \
  -X POST
```

Example response:

```
{
  "success": true,
  "message": "A test refund event has been queued for https://postatmebro.com.",
  "source": "sample",
  "payload": {
    "sale_id": "sample-sale-id",
    "refunded": true,
    "resource_name": "refund",
    "test": true,
    ...
  }
}
```

### DELETE /resource_subscriptions/:resource_subscription_id

Unsubscribe from a resource.

```
https://api.gumroad.com/v2/resource_subscriptions/:resource_subscription_id
```

cURL example:

```
curl https://api.gumroad.com/v2/resource_subscriptions/G_-mnBf9b1j9A7a4ub4nFQ== \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Gumroad CLI:

```
gumroad webhooks delete G_-mnBf9b1j9A7a4ub4nFQ==
```

Example response:

```
{
  "success": true,
  "message": "The resource_subscription was deleted successfully."
}
```
