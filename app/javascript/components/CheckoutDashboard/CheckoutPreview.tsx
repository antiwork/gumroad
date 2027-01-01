import * as React from "react";

import { CardProduct } from "$app/parsers/product";

import { Checkout } from "$app/components/Checkout";
import { CartItem } from "$app/components/Checkout/cartState";
import { CheckoutThemeProvider } from "$app/components/Checkout/checkoutTheme";
import { StateContext as PaymentStateContext, createReducer } from "$app/components/Checkout/payment";
import { type checkoutDesignPreview } from "$app/components/CheckoutDashboard/checkoutDesign";
import { Preview } from "$app/components/Preview";
import { PreviewChrome, PreviewSidebar } from "$app/components/PreviewSidebar";

export const CheckoutPreview = ({
  children,
  cartItem,
  recommendedProduct,
  stripeLinkEnabled = true,
  design,
}: {
  children?: React.ReactNode;
  cartItem: CartItem;
  recommendedProduct?: CardProduct | undefined;
  // The preview builds its own card-element config, so the settings page hands it the seller's
  // current Link setting; surfaces that don't (the upsell preview) keep Link on as they always had.
  stripeLinkEnabled?: boolean;
  design?: ReturnType<typeof checkoutDesignPreview> | undefined;
}) => {
  const paymentState = React.useMemo<ReturnType<typeof createReducer>>(
    () => [
      {
        country: "United States",
        buyerCurrency: null,
        buyerCurrencyRemint: null,
        unavailableBuyerCurrency: null,
        email: "",
        vatId: "",
        fullName: "",
        address: "",
        city: "",
        state: "",
        zipCode: "",
        saveAddress: false,
        gift: { type: "normal", email: "", note: "", hideGifter: false },
        customFieldValues: {},
        // No quote ever arrives for this sample cart; "pending" would hold the summary's loading
        // rows open forever.
        surcharges: { type: "error" },
        status: { type: "input", errors: new Set() },
        paymentMethod: "card",
        usStates: ["AA"],
        caProvinces: ["AA"],
        countries: { US: "United States" },
        tipOptions: [0, 15, 20, 25],
        savedCreditCard: null,
        paymentElementType: "card",
        willSaveCard: false,
        usingSavedCard: false,
        checkoutPayment: {
          integration: "card_element",
          fallback_reason: "checkout_preview",
          disable_wallets: false,
          request_apple_pay_merchant_tokens: false,
          payment_element_wallets: false,
          flat_payment_methods: false,
          stripe_link_enabled: stripeLinkEnabled,
          elements_options: null,
        },
        availablePaymentMethods: [],
        tip: { type: "percentage", percentage: 0 },
        emailTypoSuggestion: null,
        acknowledgedEmails: new Set<string>(),
        requireEmailTypoAcknowledgment: false,
        products: [
          {
            permalink: cartItem.product.permalink,
            name: cartItem.product.name,
            creator: cartItem.product.creator,
            requireShipping: cartItem.product.require_shipping,
            supportsPaypal: null,
            paypalCardFundingDisabled: false,
            customFields: cartItem.product.custom_fields,
            bundleProductCustomFields: [],
            testPurchase: false,
            requirePayment: !!cartItem.product.free_trial,
            quantity: 1,
            price: cartItem.price,
            payInInstallments: cartItem.pay_in_installments,
            recommended_by: null,
            shippableCountryCodes: [],
            hasTippingEnabled: cartItem.product.has_tipping_enabled,
            hasFreeTrial: false,
            isPreorder: false,
            nativeType: "digital",
            recurrence: null,
            canGift: cartItem.product.can_gift,
          },
        ],
        paypalClientId: "",
        recaptchaKey: "",
        recaptchaScoreBased: false,
        recaptchaChallengeKey: null,
        checkoutPaymentStale: false,
        resumeSubmitAfterCheckoutPayment: false,
        validationFailedCount: 0,
        paymentFailedCount: 0,
        awaitingBuyerConfirmation: false,
      },
      () => undefined,
    ],
    [cartItem],
  );

  return (
    <PreviewSidebar>
      {/* This is a synthetic sample cart, so there is no public URL that shows this exact
          preview. Showing /checkout here would point to the seller's persisted cart instead. */}
      <PreviewChrome title="Checkout preview">
        <Preview scaleFactor={0.4} {...(design ? { style: design.style } : {})}>
          <CheckoutThemeProvider value={design?.theme ?? null}>
            <PaymentStateContext.Provider value={paymentState}>
              <Checkout
                discoverUrl=""
                cart={{
                  items: [cartItem],
                  discountCodes: [],
                }}
                updateCart={() => {}}
                recommendedProducts={recommendedProduct ? [recommendedProduct] : []}
              />
              {children}
            </PaymentStateContext.Provider>
          </CheckoutThemeProvider>
        </Preview>
      </PreviewChrome>
    </PreviewSidebar>
  );
};
