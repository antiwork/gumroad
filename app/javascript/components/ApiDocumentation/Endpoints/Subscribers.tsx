import React from "react";

import CodeSnippet from "$app/components/ui/CodeSnippet";

import { ApiEndpoint } from "../ApiEndpoint";
import { ApiParameter, ApiParameters } from "../ApiParameters";
import { ApiResponseFields, renderFields } from "../ApiResponseFields";
import { SUBSCRIBER_FIELDS, SUBSCRIBER_SCHEDULED_CHANGE_FIELD } from "../responseFieldDefinitions";

export const GetSubscribers = () => (
  <ApiEndpoint
    method="get"
    path="/products/:product_id/subscribers"
    description={
      <>
        <p>
          Retrieves all of the active subscribers for one of the authenticated user's products. Available with the
          'view_sales' scope
        </p>
        <p>
          A subscription is terminated if any of failed_at, ended_at, or cancelled_at timestamps are populated and are
          in the past.
        </p>
        <p>
          A subscription's status can be one of: alive, payment_method_update_required, pending_cancellation,
          pending_failure, failed_payment, fixed_subscription_period_ended, cancelled.
        </p>
      </>
    }
  >
    <ApiParameters>
      <ApiParameter name="email" description="(optional) - Filter subscribers by this email" />
      <ApiParameter
        name="paginated"
        description='(optional, default: "false") - Set to "true" to limit the number of subscribers returned to 100.'
      />
      <ApiParameter
        name="page_key"
        description="(optional) - A key representing a page of results. It is given in the paginated response of the previous page as `next_page_key`."
      />
    </ApiParameters>
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        {
          name: "next_page_url",
          type: "string",
          description: "URL for the next page of results",
          condition: "present when paginated",
        },
        {
          name: "next_page_key",
          type: "string",
          description: "Key to pass as page_key for the next page",
          condition: "present when paginated",
        },
        {
          name: "subscribers",
          type: "array",
          description: "Array of subscriber objects",
          children: SUBSCRIBER_FIELDS,
        },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/products/0ssD7adjRklGBjS5cwlWPq==/subscribers \\
  -d "access_token=ACCESS_TOKEN" \\
  -d "paginated=true" \\
  -d "email=calvin@gumroad.com" \\
  -X GET`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`gumroad subscribers list --product 0ssD7adjRklGBjS5cwlWPq== \\
  --email calvin@gumroad.com`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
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
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const GetSubscriber = () => (
  <ApiEndpoint
    method="get"
    path="/subscribers/:id"
    description="Retrieves the details of a subscriber to this user's product. Available with the 'view_sales' scope."
  >
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        {
          name: "subscriber",
          type: "object",
          description: "The subscriber object",
          children: [...SUBSCRIBER_FIELDS, SUBSCRIBER_SCHEDULED_CHANGE_FIELD],
        },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/subscribers/P5ppE6H8XIjy2JSCgUhbAw== \\
  -d "access_token=ACCESS_TOKEN" \\
  -X GET`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">gumroad subscribers view P5ppE6H8XIjy2JSCgUhbAw==</CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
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
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const CreateManageSession = () => (
  <ApiEndpoint
    method="post"
    path="/subscribers/:id/manage_session"
    description={
      <>
        <p>
          Creates a link to a page where a member can cancel or change their seats, plan, or card. Use it for members
          who are signed in to your own app. Available with the 'manage_memberships' scope. An application created
          before December 31, 2026 doesn't have this scope: create a new one.
        </p>
        <p>
          The link works for one hour. Only give it to the person who pays. We ask the member to confirm by email when a
          change makes the membership cost more. We do the same when a change restarts a membership that was canceled or
          whose payment failed. Nothing changes until they confirm.
        </p>
        <p>
          You can also{" "}
          <a href="/help/article/44-build-gumroad-into-your-website#membership-on-your-website">
            show the page in an iframe
          </a>
          .
        </p>
      </>
    }
  >
    <ApiResponseFields>
      {renderFields([
        {
          name: "success",
          type: "boolean",
          description: "Whether the request succeeded. It is false when the membership has ended",
        },
        {
          name: "manage_session",
          type: "object",
          description: "The link",
          children: [
            { name: "url", type: "string", description: "Address of the page" },
            { name: "expires_at", type: "string", description: "ISO 8601 timestamp of when the link stops working" },
          ],
        },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/subscribers/P5ppE6H8XIjy2JSCgUhbAw==/manage_session \\
  -d "access_token=ACCESS_TOKEN" \\
  -X POST`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "manage_session": {
    "url": "https://gumroad.com/subscriptions/P5ppE6H8XIjy2JSCgUhbAw==/manage?manage_session=MANAGE_SESSION",
    "expires_at": "2027-01-04T17:38:04Z"
  }
}`}
    </CodeSnippet>
  </ApiEndpoint>
);
