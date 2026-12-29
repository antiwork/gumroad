import { Head } from "@inertiajs/react";
import * as React from "react";

import { type Result } from "$app/components/Checkout/cartState";
import { useElementDimensions } from "$app/components/useElementDimensions";
import { useRunOnce } from "$app/components/useRunOnce";

// Any site can frame a checkout, so a message holds nothing about the buyer.
const tellParent = (message: Record<string, unknown>) => window.parent.postMessage(message, "*");

// The seller looks each `id` up with `GET /v2/sales/:id`: a message alone proves no payment.
export const tellParentOfPurchase = (results: Result[]) => {
  const sales = results.flatMap(({ result }) =>
    result.success ? [{ id: result.id, permalink: result.permalink, quantity: result.quantity }] : [],
  );
  if (sales.length > 0) tellParent({ type: "purchase", sales });
};

export const EmbeddedCheckoutFrame = ({ children }: { children: React.ReactNode }) => {
  const ref = React.useRef<HTMLDivElement>(null);
  const height = useElementDimensions(ref)?.height;

  useRunOnce(() => tellParent({ type: "loaded" }));
  React.useEffect(() => {
    if (height !== undefined) tellParent({ type: "height", height });
  }, [height]);

  return (
    // flow-root keeps the receipt's margins inside the height that we report.
    <div ref={ref} className="flow-root">
      {/* A link that opened in the frame would replace the checkout, with no way back. */}
      <Head>
        <base target="_blank" />
      </Head>
      {children}
    </div>
  );
};
