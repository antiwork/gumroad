import { usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";

import { PoweredByFooter } from "$app/components/PoweredByFooter";
import { Product, useSelectionFromUrl, Props as ProductProps } from "$app/components/Product";
import { ConfigurationSelectorHandle } from "$app/components/Product/ConfigurationSelector";
import { useSelectionDiscounts } from "$app/components/Product/selectionDiscounts";
import { useElementDimensions } from "$app/components/useElementDimensions";
import { useRunOnce } from "$app/components/useRunOnce";

function IframeProductShowPage() {
  const props = cast<ProductProps>(usePage().props);

  useRunOnce(() => window.parent.postMessage({ type: "loaded" }, "*"));
  useRunOnce(() => window.parent.postMessage({ type: "translations", translations: { close: "Close" } }, "*"));

  const mainRef = React.useRef<HTMLDivElement>(null);
  const dimensions = useElementDimensions(mainRef);

  React.useEffect(() => {
    if (dimensions) window.parent.postMessage({ type: "height", height: dimensions.height }, "*");
  }, [dimensions]);

  const configurationSelectorRef = React.useRef<ConfigurationSelectorHandle>(null);
  const [selection, setSelection] = useSelectionFromUrl(props.product);
  const { discountCode, selectionDiscountCode, quote } = useSelectionDiscounts({
    product: props.product,
    discountCode: props.discount_code,
    saleLabel: null,
    initial: props.selection_discounts,
    selection,
  });

  return (
    <div>
      <div ref={mainRef}>
        <section>
          <Product
            {...props}
            discountCode={discountCode}
            selectionDiscountCode={selectionDiscountCode}
            quote={quote}
            selection={selection}
            setSelection={setSelection}
            configurationSelectorRef={configurationSelectorRef}
            openRefundPolicyInNewTab
          />
        </section>
        <PoweredByFooter className="p-0" />
      </div>
    </div>
  );
}

IframeProductShowPage.loggedInUserLayout = true;
export default IframeProductShowPage;
