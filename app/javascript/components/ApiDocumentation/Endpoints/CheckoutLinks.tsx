import React from "react";

import CodeSnippet from "$app/components/ui/CodeSnippet";

import { ApiEndpoint } from "../ApiEndpoint";
import { ApiParameter, ApiParameters } from "../ApiParameters";
import { ApiResponseFields, renderFields } from "../ApiResponseFields";

export const CreateCheckoutLink = () => (
  <ApiEndpoint
    method="post"
    path="/checkout_links"
    description={
      <>
        Build a link that opens checkout with one or more of your products, in the versions and quantities you choose
        and with your discount codes applied. Nothing is saved, so you can make a new link for every buyer. Requires the{" "}
        <code>view_public</code> scope.
      </>
    }
  >
    <ApiParameters>
      <ApiParameter
        name="products"
        description="- List of 1 to 50 products. Each one is a product ID or permalink, or an object with the fields below."
      />
      <ApiParameter name="products[][product_id]" description="- Product ID or permalink" />
      <ApiParameter
        name="products[][variant_id]"
        description={
          <>
            (optional) - ID of a version or membership tier, from the{" "}
            <a href="#variant-categories">variants endpoints</a>. Defaults to the first one in stock. Coffee products
            require it, because it sets the amount.
          </>
        }
      />
      <ApiParameter name="products[][quantity]" description="(optional) - Defaults to 1" />
      <ApiParameter
        name="codes"
        description="(optional) - List of up to 10 discount codes. Each one must cover at least one of the products. If two codes cover the same product, the buyer gets the larger discount."
      />
      <ApiParameter
        name="clear_cart"
        description="(optional, true or false, default false) - Pass true to remove everything else from the buyer's cart, including products from other creators"
      />
      <ApiParameter
        name="url_params"
        description={
          <>
            (optional) - Object of other parameters to add to the link. <code>email</code>, <code>full_name</code>, and{" "}
            <code>country</code> fill in the checkout form. Any names of your own come back as <code>url_params</code>{" "}
            in the sale ping. The request fails if you add a price, payment frequency, or rental.
          </>
        }
      />
    </ApiParameters>
    <p>
      The request fails with a message when a product can't be sold through the link, a version doesn't exist, or a code
      doesn't cover any of the products. Stock, and the dates and remaining uses of a code, are checked when the buyer
      opens the link.
    </p>
    <p>
      Rent-only products and calls aren't supported, so link to their product pages instead. The same product can be
      listed again only with a different <code>variant_id</code>, and a membership can be listed only once.
    </p>
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        { name: "url", type: "string", description: "The checkout link" },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/checkout_links \\
  -X POST \\
  -H "Authorization: Bearer ACCESS_TOKEN" \\
  -H "Content-Type: application/json" \\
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
  }'`}
    </CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "url": "https://gumroad.com/checkout?product=pencil&option=&quantity=&product=poster&option=bfi_30HLgGWL8H2wo_Gzlg%3D%3D&quantity=2&code=SPRING&clear_cart=true&email=buyer%40example.com&source_id=abc"
}`}
    </CodeSnippet>
  </ApiEndpoint>
);
