import * as React from "react";

import { formatBuyerLocalOrSetPrice } from "$app/utils/currency";

import { useLoggedInUser } from "$app/components/LoggedInUser";
import {
  applySelection,
  ConfigurationSelectorHandle,
  PriceSelection,
} from "$app/components/Product/ConfigurationSelector";
import { CtaButton } from "$app/components/Product/CtaButton";
import { needsOptionChoice } from "$app/components/Product/purchaseReadiness";
import { SubscriptionChoiceModal } from "$app/components/Product/SubscriptionChoiceModal";
import { showAlert } from "$app/components/server-components/Alert";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

type Props = Omit<React.ComponentPropsWithoutRef<typeof CtaButton>, "onClick"> & {
  setSelection?: React.Dispatch<React.SetStateAction<PriceSelection>> | undefined;
  configurationSelectorRef?: React.RefObject<ConfigurationSelectorHandle> | undefined;
  // The page's main buy button opens the subscription choice when the server sent a returning
  // member here from a ?wanted=true link (LinksController#show adds ?subscription_choice=true).
  openSubscriptionChoiceFromUrl?: boolean | undefined;
};

export const PurchaseButton = React.forwardRef<HTMLAnchorElement, Props>(
  ({ setSelection, configurationSelectorRef, openSubscriptionChoiceFromUrl, ...props }, ref) => {
    const { product, purchase, selection, discountCode, pricePending } = props;
    const loggedInUser = useLoggedInUser();
    const [checkoutUrlForModal, setCheckoutUrlForModal] = React.useState<string | null>(null);
    const buttonRef = React.useRef<HTMLAnchorElement | null>(null);
    const setButtonRef = React.useCallback(
      (node: HTMLAnchorElement | null) => {
        buttonRef.current = node;
        if (typeof ref === "function") ref(node);
        else if (ref) ref.current = node;
      },
      [ref],
    );
    const offersSubscriptionChoice = !!(
      loggedInUser &&
      purchase &&
      (purchase.membership || purchase.subscription_has_lapsed) &&
      product.is_recurring_billing
    );
    const subscriptionChoiceInUrl = new URL(useOriginalLocation()).searchParams.get("subscription_choice") === "true";
    const openedFromUrl = React.useRef(false);
    React.useEffect(() => {
      if (!openSubscriptionChoiceFromUrl || !subscriptionChoiceInUrl || openedFromUrl.current) return;
      if (pricePending || !offersSubscriptionChoice) return;
      // A selection that still needs a choice goes through the normal click and its validation.
      if (needsOptionChoice(product, selection)) return;
      const href = buttonRef.current?.href;
      if (!href) return;
      openedFromUrl.current = true;
      setCheckoutUrlForModal(href);
    }, [
      openSubscriptionChoiceFromUrl,
      subscriptionChoiceInUrl,
      pricePending,
      offersSubscriptionChoice,
      product,
      selection,
    ]);
    const { isPWYW, discountedPriceCents } = applySelection(
      product,
      discountCode?.valid ? discountCode.discount : null,
      selection,
    );

    const validate = () => {
      if (pricePending) return false;
      if (needsOptionChoice(product, selection)) {
        configurationSelectorRef?.current?.scrollIntoView({ block: "nearest" });
        configurationSelectorRef?.current?.focusRequiredInput();
        return false;
      }
      if (isPWYW && (selection.price.value === null || selection.price.value < discountedPriceCents)) {
        configurationSelectorRef?.current?.scrollIntoView({ block: "nearest" });
        setSelection?.({ ...selection, price: { ...selection.price, error: true } });
        if (selection.price.value === null) {
          configurationSelectorRef?.current?.focusRequiredInput();
          showAlert("You must input an amount", "warning");
        } else if (selection.price.value < discountedPriceCents) {
          const formattedMinPrice = formatBuyerLocalOrSetPrice(
            discountedPriceCents,
            {
              currencyCode: product.currency_code,
              buyerCurrency: product.buyer_currency,
              buyerLocalCurrencyRate: product.buyer_local_currency_rate,
              buyerLocalCurrencySubunitToUnit: product.buyer_local_currency_subunit_to_unit,
              buyerLocalPricing: product.buyer_local_pricing,
            },
            { symbolFormat: "short" },
          );
          configurationSelectorRef?.current?.focusRequiredInput();
          showAlert(`Minimum price for this product is ${formattedMinPrice}.`, "error");
        }
        return false;
      }
      if (product.native_type === "call" && !selection.callStartTime) {
        showAlert("You must select a date and time for the call", "warning");
        return false;
      }
      return true;
    };

    return (
      <>
        <CtaButton
          {...props}
          ref={setButtonRef}
          onClick={(e) => {
            if (!validate()) {
              e.preventDefault();
              return;
            }
            if (offersSubscriptionChoice) {
              e.preventDefault();
              setCheckoutUrlForModal(e.currentTarget.href);
            }
          }}
        />
        {purchase && (purchase.membership || purchase.subscription_has_lapsed) && product.is_recurring_billing ? (
          <SubscriptionChoiceModal
            purchase={purchase}
            checkoutUrl={checkoutUrlForModal ?? ""}
            onClose={() => setCheckoutUrlForModal(null)}
          />
        ) : null}
      </>
    );
  },
);
PurchaseButton.displayName = "PurchaseButton";
