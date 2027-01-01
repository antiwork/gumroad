import React from "react";

import CodeSnippet from "$app/components/ui/CodeSnippet";

import { ApiEndpoint } from "../ApiEndpoint";
import { ApiParameter, ApiParameters } from "../ApiParameters";
import { ApiResponseFields, FieldDefinition, renderFields } from "../ApiResponseFields";
import { LICENSE_DEVICE_FIELDS, LICENSE_PURCHASE_FIELDS } from "../responseFieldDefinitions";

const LicenseResponseFields = ({ extraFields = [] }: { extraFields?: FieldDefinition[] }) => (
  <ApiResponseFields>
    {renderFields([
      { name: "success", type: "boolean", description: "Whether the request succeeded" },
      { name: "uses", type: "number", description: "Current number of times this license has been used" },
      ...extraFields,
      {
        name: "purchase",
        type: "object",
        description: "The purchase associated with this license",
        children: LICENSE_PURCHASE_FIELDS,
      },
    ])}
  </ApiResponseFields>
);

export const VerifyLicense = ({ deviceLimitEnabled }: { deviceLimitEnabled: boolean }) => (
  <ApiEndpoint method="post" path="/licenses/verify" description="Verify a license">
    <ApiParameters>
      <ApiParameter
        name="product_id"
        description="(the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)"
      />
      <ApiParameter name="license_key" description="(the license key provided by your customer)" />
      <ApiParameter name="increment_uses_count" description='("true"/"false", optional, default: "true")' />
      {deviceLimitEnabled ? (
        <>
          <ApiParameter
            name="device_id"
            description="(optional) - Text that stays the same on one device, such as a random ID your app saves the first time it runs. Needed to count devices when the product limits them"
          />
          <ApiParameter
            name="device_name"
            description="(optional) - A name for the device, shown to you in your Sales dashboard. Names over 100 characters are cut"
          />
        </>
      ) : null}
    </ApiParameters>
    <LicenseResponseFields extraFields={deviceLimitEnabled ? LICENSE_DEVICE_FIELDS : []} />
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/licenses/verify \\
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \\
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \\
  -X POST`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses verify \\
  --product 32-nPAicqbLj8B_WswVlMw==`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}`}
    </CodeSnippet>
    {deviceLimitEnabled ? (
      <CodeSnippet caption="Example response with status 404 when the license is at its device limit:">
        {`{
  "success": false,
  "message": "This license key has reached its limit of 3 devices. Ask the seller to remove a device.",
  "error_code": "device_limit_reached"
}`}
      </CodeSnippet>
    ) : null}
  </ApiEndpoint>
);

export const EnableLicense = () => (
  <ApiEndpoint method="put" path="/licenses/enable" description="Enable a license">
    <ApiParameters>
      <ApiParameter
        name="product_id"
        description="(the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)"
      />
      <ApiParameter name="license_key" description="(the license key provided by your customer)" />
    </ApiParameters>
    <LicenseResponseFields />
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/licenses/enable \\
  -d "access_token=ACCESS_TOKEN" \\
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \\
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \\
  -X PUT`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses enable \\
  --product 32-nPAicqbLj8B_WswVlMw==`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const DisableLicense = () => (
  <ApiEndpoint method="put" path="/licenses/disable" description="Disable a license">
    <ApiParameters>
      <ApiParameter
        name="product_id"
        description="(the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)"
      />
      <ApiParameter name="license_key" description="(the license key provided by your customer)" />
    </ApiParameters>
    <LicenseResponseFields />
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/licenses/disable \\
  -d "access_token=ACCESS_TOKEN" \\
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \\
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \\
  -X PUT`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses disable \\
  --product 32-nPAicqbLj8B_WswVlMw==`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const DecrementUsesCount = () => (
  <ApiEndpoint method="put" path="/licenses/decrement_uses_count" description="Decrement the uses count of a license">
    <ApiParameters>
      <ApiParameter
        name="product_id"
        description="(the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)"
      />
      <ApiParameter name="license_key" description="(the license key provided by your customer)" />
    </ApiParameters>
    <LicenseResponseFields />
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/licenses/decrement_uses_count \\
  -d "access_token=ACCESS_TOKEN" \\
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \\
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \\
  -X PUT`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses decrement \\
  --product 32-nPAicqbLj8B_WswVlMw==`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const RotateLicense = () => (
  <ApiEndpoint
    method="put"
    path="/licenses/rotate"
    description="Rotate a license key. The old license key will no longer be valid."
  >
    <ApiParameters>
      <ApiParameter
        name="product_id"
        description="(the unique ID of the product — copy it from the license key block on the product's Content tab, or use the id field returned by the GET /products endpoint)"
      />
      <ApiParameter name="license_key" description="(the license key provided by your customer)" />
    </ApiParameters>
    <LicenseResponseFields />
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/licenses/rotate \\
  -d "access_token=ACCESS_TOKEN" \\
  -d "product_id=32-nPAicqbLj8B_WswVlMw==" \\
  -d "license_key=A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" \\
  -X PUT`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`echo "A1B2C3D4-E5F60718-9ABCDEF0-1234ABCD" | gumroad licenses rotate \\
  --product 32-nPAicqbLj8B_WswVlMw==`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "uses": 3,
  "purchase": {
    "seller_id": "kL0psVL2admJSYRNs-OCMg==",
    "product_id": "32-nPAicqbLj8B_WswVlMw==",
    "product_name": "licenses demo product",
    "permalink": "QMGY",
    "product_permalink": "https://sahil.gumroad.com/l/pencil",
    "email": "customer@example.com",
    "price": 0,
    "price_including_listed_tax_cents": 0,
    "tax_cents": 0,
    "gumroad_fee": 0,
    "currency": "usd",
    "quantity": 1,
    "discover_fee_charged": false,
    "can_contact": true,
    "referrer": "direct",
    "card": {
      "visual": null,
      "type": null
    },
    "order_number": 524459935,
    "sale_id": "FO8TXN-dbxYaBdahG97Y-Q==",
    "sale_timestamp": "2021-01-05T19:38:56Z",
    "purchaser_id": "5550321502811",
    "subscription_id": "GDzW4_aBdQc-o7Gbjng7lw==",
    "variants": "",
    "license_key": "85DB562A-C11D4B06-A2335A6B-8C079166",
    "is_multiseat_license": false,
    "ip_country": "United States",
    "recurrence": "monthly",
    "is_gift_receiver_purchase": false,
    "refunded": false,
    "disputed": false,
    "dispute_won": false,
    "id": "FO8TXN-dvaYbBbahG97a-Q==",
    "created_at": "2021-01-05T19:38:56Z",
    "custom_fields": [],
    "chargebacked": false, # purchase was refunded, non-subscription product only
    "subscription_ended_at": null, # subscription was ended, subscription product only
    "subscription_cancelled_at": null, # subscription was cancelled, subscription product only
    "subscription_failed_at": null # we were unable to charge the subscriber's card
  }
}`}
    </CodeSnippet>
  </ApiEndpoint>
);
