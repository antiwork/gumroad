import React from "react";

import CodeSnippet from "$app/components/ui/CodeSnippet";

import { ApiEndpoint } from "../ApiEndpoint";
import { ApiParameter, ApiParameters } from "../ApiParameters";
import { ApiResponseFields, type FieldDefinition, renderFields } from "../ApiResponseFields";

const UTM_LINK_FIELDS: FieldDefinition[] = [
  { name: "id", type: "string", description: "Unique identifier for the UTM link" },
  { name: "title", type: "string", description: "Title of the link" },
  { name: "short_url", type: "string", description: "Short link that redirects to utm_url" },
  {
    name: "utm_url",
    type: "string | null",
    description: "Destination URL with the UTM parameters, or null if the destination is gone",
  },
  {
    name: "target_resource_type",
    type: "string",
    description: 'One of "profile_page", "subscribe_page", "product_page", or "post_page"',
  },
  {
    name: "target_resource_id",
    type: "string | null",
    description: "ID of the product or post",
    condition: "null for profile and subscribe pages",
  },
  { name: "utm_source", type: "string", description: "utm_source value" },
  { name: "utm_medium", type: "string", description: "utm_medium value" },
  { name: "utm_campaign", type: "string", description: "utm_campaign value" },
  { name: "utm_term", type: "string | null", description: "utm_term value" },
  { name: "utm_content", type: "string | null", description: "utm_content value" },
  { name: "enabled", type: "boolean", description: "False when the link is disabled" },
  { name: "total_clicks", type: "number", description: "Total clicks" },
  { name: "unique_clicks", type: "number", description: "Unique clicks" },
  { name: "created_at", type: "string", description: "Creation time" },
  { name: "updated_at", type: "string", description: "Last update time" },
];

export const GetUtmLinks = () => (
  <ApiEndpoint
    method="get"
    path="/utm_links"
    description="Retrieve the seller's UTM links, newest first, 100 per page. Deleted links are not included; disabled links are. Requires the view_public scope."
  >
    <ApiParameters>
      <ApiParameter
        name="page_key"
        description="(optional) - A key representing a page of results. It is given in the response of the previous page as `next_page_key`."
      />
    </ApiParameters>
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        {
          name: "utm_links",
          type: "array",
          description: "Array of UTM link objects, at most 100",
          children: UTM_LINK_FIELDS,
        },
        {
          name: "next_page_key",
          type: "string",
          description: "Key to pass as page_key for the next page",
          condition: "present when more results exist",
        },
        {
          name: "next_page_url",
          type: "string",
          description: "URL for the next page of results",
          condition: "present when more results exist",
        },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/utm_links \\
  -d "access_token=ACCESS_TOKEN" \\
  -X GET`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "next_page_key": "20261201120000123456-857093235",
  "next_page_url": "/v2/utm_links?page_key=20261201120000123456-857093235",
  "utm_links": [{
    "id": "bfi_30HLgGWL8H2wo_Gzlg==",
    "title": "Launch newsletter",
    "short_url": "https://gumroad.com/u/a1b2c3d4",
    "utm_url": "https://seller.gumroad.com/l/pencil?utm_source=newsletter&utm_medium=email&utm_campaign=launch",
    "target_resource_type": "product_page",
    "target_resource_id": "A-m3CDDC5dlrSdKZp0RFhA==",
    "utm_source": "newsletter",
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
}`}
    </CodeSnippet>
  </ApiEndpoint>
);
