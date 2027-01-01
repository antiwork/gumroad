import { XCircle } from "@boxicons/react";
import * as React from "react";

import { createAccount, CreateAccountPayload } from "$app/data/account";
import type { ErrorLineItemResult, LineItemResult, SuccessfulLineItemResult } from "$app/data/purchase";
import { trackUserProductAction } from "$app/data/user_action_event";
import { classNames } from "$app/utils/classNames";
import { withExpandedUSDSymbol } from "$app/utils/currency";
import { isInAppBrowser } from "$app/utils/inAppBrowser";
import { freeSignupSummary } from "$app/utils/purchaseConfirmation";
import { assertResponseError } from "$app/utils/request";

import { Button, NavigationButton } from "$app/components/Button";
import { CartItem, usesFreeTrial } from "$app/components/Checkout/cartState";
import { InAppBrowserNotice } from "$app/components/Checkout/InAppBrowserNotice";
import { useState } from "$app/components/Checkout/payment";
import { DiscordButton } from "$app/components/DiscordButton";
import { useDomains } from "$app/components/DomainSettings";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

export const LineItem = ({
  name,
  price,
  quantity,
  card,
}: {
  name: string;
  price?: string | undefined;
  quantity?: number | undefined;
  card?: boolean;
}) => (
  <>
    {/* h3 keeps the document outline monotonic: the card's section heading is an h2. */}
    <h3 className={classNames("product-details", card ? "grow font-bold" : "")}>
      <div className="product-name">
        {name}
        {quantity ? <span className="quantity"> × {quantity}</span> : null}
      </div>
    </h3>
    {price ? <div className="receipt-price">{price}</div> : null}
  </>
);

export const LineItemResultEntry = ({
  name,
  result,
  ...refusal
}: { name: string; result: LineItemResult } & RefusalProps) =>
  result.success ? (
    <SuccessfulLineItemResultEntry name={name} result={result} />
  ) : (
    <FailedLineItemResultEntry name={name} result={result} {...refusal} />
  );

// Set when other lines were paid: the price of a refused line would read as a part of that charge.
type RefusalProps = { notCharged?: boolean; action?: React.ReactNode };

const OwnerSignInRemedy = () => {
  const { appDomain } = useDomains();
  const location = useOriginalLocation();
  return (
    <p>
      If you own this product,{" "}
      {/* _top: a checkout framed on another site never keeps the login cookie, so sign in in the top window (as CtaButton does). */}
      <a href={Routes.login_url({ host: appDomain, next: location })} target="_top">
        sign in to Gumroad
      </a>{" "}
      and try again.
    </p>
  );
};

const FailedLineItemResultEntry = ({
  name,
  result,
  notCharged = false,
  action = null,
}: { name: string; result: ErrorLineItemResult } & RefusalProps) => {
  const { appDomain } = useDomains();
  const message = result.error_message ?? "Sorry, something went wrong.";
  // Only the server knows whether the cart survived; every line can fail after a paid one cleared it.
  const backToCheckout = "cart_retained" in result && !!result.cart_retained;
  return (
    <CardContent asChild details>
      <section className="space-y-3">
        <div className="flex flex-wrap items-center justify-between gap-4">
          <LineItem
            name={name}
            price={
              notCharged
                ? "Not charged"
                : "formatted_price" in result && result.formatted_price
                  ? withExpandedUSDSymbol(result.formatted_price, "usd")
                  : undefined
            }
            card
          />
        </div>
        <Alert variant="warning">
          <div dangerouslySetInnerHTML={{ __html: message }} />
          {"owner_sign_in_remedy" in result && result.owner_sign_in_remedy ? <OwnerSignInRemedy /> : null}
          {backToCheckout && "new_customer_offer_code_refused" in result && result.new_customer_offer_code_refused ? (
            <p>Go back to checkout to continue without this code.</p>
          ) : null}
        </Alert>
        {backToCheckout ? (
          <NavigationButton href={Routes.checkout_url({ host: appDomain })}>Back to checkout</NavigationButton>
        ) : null}
        {action}
      </section>
    </CardContent>
  );
};

const SuccessfulLineItemResultEntry = ({ name, result }: { name: string; result: SuccessfulLineItemResult }) => {
  const user = useLoggedInUser();
  const trackViewContentClick = () => {
    if (!user) return;
    void trackUserProductAction({
      name: "receipt_view_content",
      permalink: result.permalink,
    });
  };

  const currencyCode = result.buyer_presentment_currency ?? result.currency_type;

  return (
    <>
      <CardContent>
        {/* grow makes this row span the full card width so the price lands at the card
            edge, matching the failed line item's layout. */}
        <Card borderless asChild className="grow">
          <section>
            <CardContent>
              <LineItem
                name={[name, result.variants_displayable].filter(Boolean).join(" ")}
                quantity={result.show_quantity ? result.quantity : undefined}
                price={withExpandedUSDSymbol(result.price, currencyCode)}
                card
              />
            </CardContent>
            {result.enabled_integrations.discord && result.redirect_token ? (
              <CardContent>
                <DiscordButton
                  purchaseId={result.id}
                  token={result.redirect_token}
                  connected={false}
                  redirectSettings={{ host: result.domain, protocol: result.protocol }}
                  customState={JSON.stringify({
                    seller_id: result.seller_id,
                    is_custom_domain: !window.location.hostname.endsWith(result.domain.replace("app.", "")),
                  })}
                />
              </CardContent>
            ) : null}
            {result.content_url ? (
              <CardContent>
                <NavigationButton
                  href={result.content_url}
                  color="accent"
                  target="_blank"
                  onClick={trackViewContentClick}
                  className="grow basis-0"
                >
                  {result.view_content_button_text}
                </NavigationButton>
              </CardContent>
            ) : null}
            {result.is_gift_sender_purchase ? (
              <CardContent>
                <div className="grow text-muted">
                  {result.gift_sender_text}{" "}
                  {result.has_files
                    ? "They'll get an email with your note and a download link."
                    : "They'll get an email with your note."}
                </div>
              </CardContent>
            ) : result.extra_purchase_notice ? (
              <CardContent>
                <div className="grow text-muted">{result.extra_purchase_notice}</div>
              </CardContent>
            ) : null}
            {result.is_gift_receiver_purchase ? (
              <CardContent>
                <div className="grow text-muted">{result.gift_receiver_text}</div>
              </CardContent>
            ) : null}
            {result.test_purchase_notice ? (
              <CardContent>
                <div className="grow text-muted">{result.test_purchase_notice}</div>
              </CardContent>
            ) : null}
            <CardContent>
              {/* A button, not the subdued inline link this used to be: the download page
                  already promotes the same action, and the inline text was easy to miss on
                  the one screen every buyer sees after paying. Same target, same new tab.
                  Shown on every line, free ones included: the invoice page renders for a $0
                  purchase too (a business buyer still needs the paperwork for it). */}
              <NavigationButton
                href={Routes.new_purchase_invoice_path(result.id, { email: result.email })}
                target="_blank"
                rel="noreferrer"
                className="grow basis-0"
              >
                Generate invoice
              </NavigationButton>
            </CardContent>
          </section>
        </Card>
      </CardContent>

      {result.has_shipping_to_show ? (
        <CardContent>
          <Card borderless asChild className="grow">
            <section>
              <CardContent>
                <LineItem name="Shipping" price={withExpandedUSDSymbol(result.shipping_amount, currencyCode)} card />
              </CardContent>
            </section>
          </Card>
        </CardContent>
      ) : null}

      {result.has_sales_tax_to_show ? (
        <CardContent>
          <Card borderless asChild className="grow">
            <section>
              <CardContent>
                <LineItem
                  name={result.sales_tax_label ?? ""}
                  price={withExpandedUSDSymbol(result.sales_tax_amount, currencyCode)}
                  card
                />
              </CardContent>
            </section>
          </Card>
        </CardContent>
      ) : null}
    </>
  );
};

export const CreateAccountForm = ({
  createAccountData,
  className,
}: {
  createAccountData: Pick<CreateAccountPayload, "email" | "cardParams" | "purchaseId">;
  className?: string | undefined;
}) => {
  const [password, setPassword] = React.useState("");
  const [status, setStatus] = React.useState<"idle" | "processing" | "success">("idle");

  const startAccountCreation = async () => {
    setStatus("processing");

    try {
      await createAccount({
        ...createAccountData,
        buyerSignup: true,
        password,
        termsAccepted: true,
      });
      setStatus("success");
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
      setStatus("idle");
    }
  };

  const uid = React.useId();

  return (
    <form
      onSubmit={(evt) => {
        evt.preventDefault();
        void startAccountCreation();
      }}
      className={classNames("flex flex-col gap-4", className)}
    >
      {status === "success" ? (
        <Alert variant="success">Done! Your account has been created. You'll get a confirmation email shortly.</Alert>
      ) : (
        <>
          <div className="space-y-1">
            <h3>Create an account (optional)</h3>
            <p className="text-muted">Keep your Gumroad purchases in one library.</p>
          </div>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}email`}>Email</Label>
            </FieldsetTitle>
            <Input type="text" readOnly value={createAccountData.email} id={`${uid}email`} />
          </Fieldset>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}password`}>Password</Label>
            </FieldsetTitle>
            <Input
              type="password"
              autoComplete="new-password"
              value={password}
              onChange={(evt) => setPassword(evt.target.value)}
              id={`${uid}password`}
            />
          </Fieldset>

          <div className="space-y-2">
            <Button type="submit" color="primary" disabled={status === "processing"} className="w-full">
              {status === "processing" ? "Signing up..." : "Sign up"}
            </Button>
            <FieldsetDescription className="text-center">
              By signing up, you agree to our{" "}
              {/* Opens in a new tab: the receipt is in-memory checkout state, so navigating
                  away would destroy it with no way back. */}
              <a href="https://gumroad.com/terms" target="_blank" rel="noreferrer">
                Terms of Use
              </a>
              .
            </FieldsetDescription>
          </div>
        </>
      )}
    </form>
  );
};

// The codes a failed charge can carry. Every other code is a refusal that no browser can change (sold
// out, bad discount code, blocked buyer).
const PAYMENT_FAILURE_ERROR_CODES = new Set([
  "card_declined_fraudulent",
  "card_declined_insufficient_funds",
  "credit_card_not_provided",
  "invalid_number",
  "paypal_payer_account_declined_payment",
  "paypal_payer_cancelled_billing_agreement",
  "paypal_unavailable",
  "processing_error",
  "processor_invalid_request",
  "requires_authentication",
  "stripe_unavailable",
]);

// Most card declines carry no code, and PayPal's own decline codes are numbers.
const isPaymentFailure = (result: LineItemResult) => {
  if (result.success) return false;
  const code = "error_code" in result ? result.error_code : null;
  return !code || PAYMENT_FAILURE_ERROR_CODES.has(code) || /^\d+$/u.test(code);
};

const isSoldOut = (result: LineItemResult) =>
  !result.success &&
  "error_code" in result &&
  (result.error_code === "product_sold_out" || result.error_code === "variant_sold_out");

type PurchaseResults = { item: CartItem; result: LineItemResult }[];

// The buyer of one seller's products goes back to that seller's store, not to Discover.
const closeUrl = (results: PurchaseResults, discoverUrl: string) => {
  const store = results[0]?.item.product.creator;
  return store && results.every(({ item }) => item.product.creator.id === store.id) ? store.profile_url : discoverUrl;
};

export const Receipt = ({
  results,
  discoverUrl,
  canBuyerSignUp,
  shareUrl = null,
  onRetry = null,
}: {
  results: PurchaseResults;
  // Null in a frame on the seller's site, which has its own title and way to close it.
  discoverUrl: string | null;
  canBuyerSignUp: boolean;
  shareUrl?: string | null;
  onRetry?: (() => void) | null;
}) => {
  const user = useLoggedInUser();
  const [state] = useState();
  if (state.status.type !== "finished") return null;
  const freeSignup = freeSignupSummary(results);
  // When one line went through, payments work in this browser and another one would not help.
  const showInAppBrowserNotice =
    isInAppBrowser() &&
    !results.some(({ result }) => result.success) &&
    results.some(({ result }) => isPaymentFailure(result));
  // With a retry, the refused lines come first and the last one of them carries the button for all.
  const refused = onRetry ? results.filter(({ result }) => !result.success) : [];
  const lines = onRetry ? results.filter(({ result }) => result.success) : results;
  const payButton =
    onRetry && !refused.every(({ result }) => isSoldOut(result)) ? (
      <Button color="primary" className="w-full" onClick={onRetry}>
        {refused.length === 1 ? "Pay for this item" : "Pay for the remaining items"}
      </Button>
    ) : null;
  const card = (
    <Card className={classNames("mx-auto max-w-2xl", discoverUrl && "my-8")}>
      {discoverUrl ? (
        <CardContent asChild>
          <header>
            {/* Intentionally not a heading: this is card chrome (a title bar), not document
                structure — keeping it out of the outline avoids an h4 before the h2 below. */}
            <div className="font-bold">Checkout</div>
            <a
              href={closeUrl(results, discoverUrl)}
              aria-label="Close"
              className="text-muted transition-colors hover:text-foreground"
            >
              <XCircle className="size-5" />
            </a>
          </header>
        </CardContent>
      ) : null}
      <CardContent asChild details>
        <header className="space-y-1">
          <h2>
            {onRetry
              ? "Some items weren't paid for"
              : results.some(({ result }) => !result.success)
                ? "Summary"
                : freeSignup.free
                  ? `You signed up${freeSignup.sellerName ? ` with ${freeSignup.sellerName}` : ""} for free`
                  : "Your purchase was successful!"}
          </h2>

          {results.some(({ result }) => result.success) ? (
            <p className="text-muted">
              {results.some(
                ({ result, item }) =>
                  result.success && result.non_formatted_price > 0 && !item.product.is_preorder && !usesFreeTrial(item),
              )
                ? `We charged your card${onRetry ? " for the rest" : ""} and sent a receipt to ${state.email}`
                : freeSignup.free
                  ? `We emailed the details to ${state.email}`
                  : `We sent a receipt to ${state.email}`}
            </p>
          ) : null}
        </header>
      </CardContent>
      {showInAppBrowserNotice ? (
        <CardContent details>
          <div className="w-full">
            <InAppBrowserNotice url={shareUrl} />
          </div>
        </CardContent>
      ) : null}
      {refused.map(({ result, item }, key) => (
        <LineItemResultEntry
          key={key}
          result={result}
          name={item.product.name}
          notCharged
          action={key === refused.length - 1 ? payButton : null}
        />
      ))}
      {lines.map(({ result, item }, key) => (
        <LineItemResultEntry key={key} result={result} name={item.product.name} />
      ))}
      {!user && canBuyerSignUp ? (
        <CardContent details>
          <CreateAccountForm
            className="mx-auto w-full max-w-md"
            createAccountData={{
              email: state.email,
              cardParams:
                // Client-confirm methods live in a Stripe ConfirmationToken and carry no
                // cardParamsResult — reading it crashes the whole receipt view (#5784).
                state.status.paymentMethod.type === "not-applicable" ||
                state.status.paymentMethod.type === "saved" ||
                state.status.paymentMethod.type === "payment-element-client-confirm"
                  ? null
                  : state.status.paymentMethod.cardParamsResult.cardParams,
            }}
          />
        </CardContent>
      ) : null}
    </Card>
  );
  // In a frame the receipt takes the place of the form, so it stands in the same box as the form.
  return discoverUrl ? (
    card
  ) : (
    <div data-slot="checkout-page" className="p-4">
      {card}
    </div>
  );
};
