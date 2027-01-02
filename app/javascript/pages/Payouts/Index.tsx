import { ArrowInDownSquareHalf, Calendar, CheckCircle, Clock, Cog } from "@boxicons/react";
import { Link, router, usePage } from "@inertiajs/react";
import classNames from "classnames";
import { parseISO } from "date-fns";
import * as React from "react";

import { exportPayouts } from "$app/data/balance";
import { formatPriceCentsWithCurrencySymbol, formatPriceCentsWithoutCurrencySymbol } from "$app/utils/currency";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError } from "$app/utils/request";

import { Button, NavigationButton } from "$app/components/Button";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Modal } from "$app/components/Modal";
import {
  type BankAccount,
  type CurrentPayoutsDataAndPaymentMethodWithUserPayable,
  type EarlyPayout,
  type PastPayoutsDataAndPaymentMethod,
  type PayoutsProps,
  type PaypalAccount,
} from "$app/components/Payouts";
import { AutomaticPayoutHoldNotice } from "$app/components/Payouts/AutomaticPayoutHoldNotice";
import { ChargebackRateWarningNotice } from "$app/components/Payouts/ChargebackRateWarningNotice";
import { ExportPayoutsPopover } from "$app/components/Payouts/ExportPayoutsPopover";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { InputGroup } from "$app/components/ui/InputGroup";
import { Label } from "$app/components/ui/Label";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Pill } from "$app/components/ui/Pill";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { Select } from "$app/components/ui/Select";
import { Tab, Tabs } from "$app/components/ui/Tabs";
import { useUserAgentInfo } from "$app/components/UserAgent";
import useRouteLoading from "$app/components/useRouteLoading";
import { WithTooltip } from "$app/components/WithTooltip";

import placeholder from "$assets/images/placeholders/payouts.png";

const MINIMUM_INSTANT_PAYOUT_AMOUNT_CENTS = 100;
const MAXIMUM_INSTANT_PAYOUT_AMOUNT_CENTS = 999900;

type StripeConnectAccount = { payout_method_type: "stripe_connect"; stripe_connect_account_id: string };

type PayoutPeriodData = CurrentPayoutsDataAndPaymentMethodWithUserPayable | PastPayoutsDataAndPaymentMethod;

const Period = ({
  payoutPeriodData,
  currentHold,
}: {
  payoutPeriodData: PayoutPeriodData;
  currentHold?: "reserve" | "paused" | null;
}) => {
  const { should_be_shown_currencies_always: showUSDSuffix } = payoutPeriodData;
  const [isCSVDownloadInProgress, setIsCSVDownloadInProgress] = React.useState(false);

  const formatDollarAmount = (amount: number) =>
    `${formatPriceCentsWithCurrencySymbol("usd", Math.abs(amount), {
      symbolFormat: "short",
      noCentsIfWhole: false,
    })} ${showUSDSuffix ? "USD" : ""}`;

  const formatNegativeDollarAmount = (amount: number) => `- ${formatDollarAmount(amount)}`;

  const handleRequestPayoutCSV = asyncVoid(async () => {
    if (!("payment_external_id" in payoutPeriodData)) {
      showAlert("Sorry, something went wrong. Please try again.", "error");
      return;
    }

    setIsCSVDownloadInProgress(true);

    try {
      await exportPayouts([payoutPeriodData.payment_external_id]);
      showAlert("You will receive an email in your inbox shortly with the data you've requested.", "success");
    } catch (e) {
      assertResponseError(e);
      showAlert("Sorry, something went wrong. Please try again.", "error");
    }
    setIsCSVDownloadInProgress(false);
  });

  const periodHasReserve =
    "payout_reserve_percent" in payoutPeriodData && payoutPeriodData.payout_reserve_percent != null;
  const hasReserve = currentHold === "reserve" && periodHasReserve;
  const hasEstimate =
    hasReserve &&
    payoutPeriodData.payout_cents > 0 &&
    Boolean(payoutPeriodData.payout_date_formatted) &&
    (payoutPeriodData.payout_method_type === "bank" || payoutPeriodData.payout_method_type === "paypal");

  function currentPayoutHeading(payoutStatus: string, payoutDateFormatted: string) {
    switch (payoutStatus) {
      case "processing":
        return `Payout initiated on ${payoutDateFormatted}`;
      case "payable":
        return payoutPeriodData.payout_method_type === "none"
          ? "Next payout: needs a payout method"
          : `Next payout: ${payoutDateFormatted}`;
      case "paused":
        if (hasEstimate) return `Estimated payout on ${payoutDateFormatted}`;
        if (hasReserve)
          return payoutPeriodData.payout_cents === 0 ? "No payout this period" : "Payout date unavailable";
        return "Next payout: paused";
      case "completed":
        return payoutDateFormatted;
      default:
        return payoutDateFormatted;
    }
  }

  // The current period can be cached. A live pause always takes precedence.
  const heading = currentPayoutHeading(
    currentHold && payoutPeriodData.status === "payable" ? "paused" : payoutPeriodData.status,
    payoutPeriodData.payout_date_formatted,
  );

  return (
    <section aria-label="Payout period">
      <div className="flex items-center gap-4 max-sm:flex-wrap max-sm:gap-y-2 mobile-app:max-sm:gap-y-0.5">
        <div className="flex grow basis-36 flex-wrap items-center gap-x-4 gap-y-1 sm:contents mobile-app:gap-y-0.5">
          {payoutPeriodData.status === "completed" ? <span>{heading}</span> : <h2>{heading}</h2>}
          {"type" in payoutPeriodData && payoutPeriodData.type === "instant" ? <Pill size="small">Instant</Pill> : null}
          {"type" in payoutPeriodData && payoutPeriodData.type === "early" ? <Pill size="small">Early</Pill> : null}
        </div>
        <span className="ml-auto max-sm:order-last max-sm:ml-0 max-sm:basis-full">
          {payoutPeriodData.displayable_payout_period_range}
        </span>
        {payoutPeriodData.status === "completed" && payoutPeriodData.payment_external_id ? (
          <Button
            color="primary"
            className="shrink-0 max-sm:ml-auto"
            disabled={isCSVDownloadInProgress}
            onClick={handleRequestPayoutCSV}
          >
            <ArrowInDownSquareHalf aria-hidden="true" className="size-5" />
            Export
          </Button>
        ) : null}
      </div>
      <Card className="mobile-app:mt-2!" style={{ marginTop: "var(--spacer-4)" }}>
        <CardContent>
          <h4 className="grow font-bold">Sales</h4>
          <div>{formatDollarAmount(payoutPeriodData.sales_cents)}</div>
        </CardContent>
        {payoutPeriodData.credits_cents > 0 ? (
          <CardContent>
            <h4 className="grow font-bold">Credits</h4>
            <div>{formatDollarAmount(payoutPeriodData.credits_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.affiliate_credits_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">Affiliate or collaborator fees received</h4>
            <div>{formatDollarAmount(payoutPeriodData.affiliate_credits_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.discover_fees_cents !== 0 || payoutPeriodData.direct_fees_cents !== 0 ? (
          <>
            {payoutPeriodData.discover_fees_cents !== 0 ? (
              <CardContent>
                <div className="grow">
                  <h4 className="font-bold">
                    Discover sales{" "}
                    <a href="/help/article/66-gumroads-fees" target="_blank" rel="noreferrer">
                      fees
                    </a>
                  </h4>
                  {payoutPeriodData.discover_sales_count > 0 ? (
                    <small className="block text-muted">
                      on {payoutPeriodData.discover_sales_count}{" "}
                      {payoutPeriodData.discover_sales_count === 1 ? "sale" : "sales"}
                    </small>
                  ) : null}
                </div>
                <div>{formatNegativeDollarAmount(payoutPeriodData.discover_fees_cents)}</div>
              </CardContent>
            ) : null}
            {payoutPeriodData.direct_fees_cents !== 0 ? (
              <CardContent>
                <div className="grow">
                  <h4 className="font-bold">
                    Direct sales{" "}
                    <a href="/help/article/66-gumroads-fees" target="_blank" rel="noreferrer">
                      fees
                    </a>
                  </h4>
                  {payoutPeriodData.direct_sales_count > 0 ? (
                    <small className="block text-muted">
                      on {payoutPeriodData.direct_sales_count}{" "}
                      {payoutPeriodData.direct_sales_count === 1 ? "sale" : "sales"}
                    </small>
                  ) : null}
                </div>
                <div>{formatNegativeDollarAmount(payoutPeriodData.direct_fees_cents)}</div>
              </CardContent>
            ) : null}
          </>
        ) : (
          <CardContent>
            <h4 className="grow font-bold">
              <a href="/help/article/66-gumroads-fees" target="_blank" rel="noreferrer">
                Fees
              </a>
            </h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.fees_cents)}</div>
          </CardContent>
        )}
        {payoutPeriodData.refunds_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">Refunds</h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.refunds_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.chargebacks_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">
              <a href="/help/article/134-how-does-gumroad-handle-chargebacks" target="_blank" rel="noreferrer">
                Chargebacks
              </a>
            </h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.chargebacks_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.credits_cents < 0 ? (
          <CardContent>
            <h4 className="grow font-bold">
              <a href="/help/article/269-balance-page" target="_blank" rel="noreferrer">
                Credits
              </a>
            </h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.credits_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.loan_repayment_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">Loan repayments</h4>
            <div>
              {payoutPeriodData.loan_repayment_cents > 0
                ? formatDollarAmount(payoutPeriodData.loan_repayment_cents)
                : formatNegativeDollarAmount(payoutPeriodData.loan_repayment_cents)}
            </div>
          </CardContent>
        ) : null}
        {payoutPeriodData.affiliate_fees_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">Affiliate or collaborator fees paid</h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.affiliate_fees_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.paypal_payout_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">
              <a href="/help/article/275-paypal-connect" target="_blank" rel="noreferrer">
                PayPal payouts
              </a>
            </h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.paypal_payout_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.stripe_connect_payout_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">
              <a href="/help/article/330-stripe-connect" target="_blank" rel="noreferrer">
                Stripe Connect payouts
              </a>
            </h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.stripe_connect_payout_cents)}</div>
          </CardContent>
        ) : null}
        {"payout_reserve_cents" in payoutPeriodData &&
        payoutPeriodData.payout_reserve_cents != null &&
        payoutPeriodData.payout_reserve_cents > 0 &&
        payoutPeriodData.payout_reserve_percent != null ? (
          <CardContent>
            <h4 className="grow font-bold">Held back by chargeback reserve</h4>
            <div>{formatNegativeDollarAmount(payoutPeriodData.payout_reserve_cents)}</div>
          </CardContent>
        ) : null}
        {"payout_waiting_cents" in payoutPeriodData &&
        payoutPeriodData.payout_waiting_cents != null &&
        payoutPeriodData.payout_waiting_cents > 0 ? (
          <CardContent>
            <div className="grow">
              <h4 className="font-bold">Waiting for a later payout</h4>
              {payoutPeriodData.payout_cents === 0 &&
              payoutPeriodData.payout_waiting_cents < payoutPeriodData.minimum_payout_amount_cents ? (
                <small className="block text-muted">
                  You need at least {formatMinimumPayout(payoutPeriodData, { noCentsIfWhole: false })} after the
                  reserve.
                </small>
              ) : null}
            </div>
            <div>{formatNegativeDollarAmount(payoutPeriodData.payout_waiting_cents)}</div>
          </CardContent>
        ) : null}
        {payoutPeriodData.taxes_cents !== 0 ? (
          <CardContent>
            <h4 className="grow font-bold">
              <a href="/help/article/121-sales-tax-on-gumroad" target="_blank" rel="noreferrer">
                Taxes
              </a>
            </h4>
            <div>
              <WithTooltip
                position="top"
                tip="Gumroad does not collect tax for you; this is a calculation to help you with remittance."
              >
                <span>{formatDollarAmount(payoutPeriodData.taxes_cents)}</span>
              </WithTooltip>
            </div>
          </CardContent>
        ) : null}
        {periodHasReserve && !hasEstimate ? null : (
          <CardContent>
            {(() => {
              const isCurrentPeriod = payoutPeriodData.is_current_period;
              switch (payoutPeriodData.payout_method_type) {
                case "stripe_connect":
                  if ("stripe_connect_account_id" in payoutPeriodData) {
                    return (
                      <PeriodStripeConnectAccount
                        isCurrentPeriod={isCurrentPeriod}
                        stripeConnectAccount={{
                          ...payoutPeriodData,
                          payout_method_type: "stripe_connect",
                          stripe_connect_account_id: payoutPeriodData.stripe_connect_account_id,
                          payout_currency: payoutPeriodData.payout_currency,
                        }}
                      />
                    );
                  }
                  return null;
                case "bank":
                  return (
                    <PeriodBankAccount
                      isEstimate={hasReserve}
                      isCurrentPeriod={isCurrentPeriod}
                      bankAccount={{
                        ...payoutPeriodData,
                        arrival_date: "arrival_date" in payoutPeriodData ? payoutPeriodData.arrival_date : null,
                        status: payoutPeriodData.status,
                        payout_currency: payoutPeriodData.payout_currency,
                      }}
                    />
                  );
                case "paypal":
                  return (
                    <PeriodPaypalAccount
                      isEstimate={hasReserve}
                      isCurrentPeriod={isCurrentPeriod}
                      paypalAccount={payoutPeriodData}
                    />
                  );
                case "legacy-na":
                  return <PeriodNoAccount />;
                case "none":
                  return <PeriodMissingPayoutMethod />;
              }
            })()}
            <div className="payout-amount">
              <span>
                {payoutPeriodData.payout_displayed_amount}
                {payoutPeriodData.status === "payable" && payoutPeriodData.should_be_shown_currencies_always
                  ? "USD"
                  : ""}
              </span>
            </div>
          </CardContent>
        )}
      </Card>
    </section>
  );
};

const PeriodEmpty = ({ canOpenSettings }: { canOpenSettings: boolean }) => (
  <div className="period period-empty full column">
    <Placeholder>
      <PlaceholderImage src={placeholder} />
      <h2>Let's get you paid.</h2>
      Reach your minimum payout threshold to be paid out.
      {canOpenSettings ? (
        <NavigationButton color="accent" href={Routes.settings_payments_path()}>
          View payout threshold
        </NavigationButton>
      ) : null}
      <a href="/help/article/269-balance-page">Learn about payouts</a>
    </Placeholder>
  </div>
);

const PeriodStripeConnectAccount = ({
  isCurrentPeriod,
  stripeConnectAccount,
}: {
  isCurrentPeriod: boolean;
  stripeConnectAccount: StripeConnectAccount & { payout_currency: string };
}) => (
  <h4>
    {isCurrentPeriod
      ? stripeConnectAccount.payout_currency.toUpperCase() !== "USD"
        ? `Will be converted to ${stripeConnectAccount.payout_currency.toUpperCase()} and sent to:`
        : "Will be sent to:"
      : null}{" "}
    {"Stripe account: "}
    <a href={`https://dashboard.stripe.com/${stripeConnectAccount.stripe_connect_account_id}`}>
      {stripeConnectAccount.stripe_connect_account_id}
    </a>
  </h4>
);

const PeriodBankAccount = ({
  isCurrentPeriod,
  isEstimate,
  bankAccount,
}: {
  isCurrentPeriod: boolean;
  isEstimate: boolean;
  bankAccount: BankAccount & { arrival_date?: string | null; status?: string; payout_currency: string };
}) => (
  <div style={{ display: "flex", flexDirection: "column", gap: "var(--spacer-2)" }}>
    <div style={{ display: "flex", alignItems: "center", gap: "var(--spacer-2)" }}>
      {bankAccount.arrival_date ? (
        bankAccount.status === "completed" ? (
          <CheckCircle pack="filled" className="size-5" />
        ) : (
          <Clock className="size-5" />
        )
      ) : null}
      <h4>
        {bankAccount.arrival_date ? (
          <>
            {bankAccount.status === "completed" ? "Deposited " : "Expected deposit "}
            {"bank_name" in bankAccount && <span>to {bankAccount.bank_name} </span>}
            <span>on {bankAccount.arrival_date}</span>
          </>
        ) : (
          <>
            {isEstimate
              ? `Payout account (${bankAccount.payout_currency.toUpperCase()}) `
              : isCurrentPeriod
                ? bankAccount.payout_currency.toUpperCase() !== "USD"
                  ? `Will be converted to ${bankAccount.payout_currency.toUpperCase()} and sent to: `
                  : "Will be sent to: "
                : null}
            {"bank_name" in bankAccount && <span>{bankAccount.bank_name}</span>}
          </>
        )}
      </h4>
    </div>
    <p className="text-xs">
      {bankAccount.bank_account_type === "CANADIAN" ? (
        <>
          <span>
            Transit number: <span>{"transit_number" in bankAccount ? bankAccount.transit_number : ""}</span>
          </span>{" "}
          <span>
            Institution number: <span>{"institution_number" in bankAccount ? bankAccount.institution_number : ""}</span>
          </span>
        </>
      ) : bankAccount.bank_account_type === "CARD" ? (
        <span>
          Card: <span>{"routing_number" in bankAccount ? bankAccount.routing_number : ""}</span>
        </span>
      ) : "routing_number" in bankAccount ? (
        <span>
          Routing number: <span>{bankAccount.routing_number}</span>
        </span>
      ) : null}{" "}
      {"account_number" in bankAccount ? (
        <span>
          Account: <span>{bankAccount.account_number}</span>
        </span>
      ) : null}
    </p>
  </div>
);

const PeriodPaypalAccount = ({
  isCurrentPeriod,
  isEstimate,
  paypalAccount,
}: {
  isCurrentPeriod: boolean;
  isEstimate: boolean;
  paypalAccount: PaypalAccount;
}) => (
  <h4>
    {isEstimate ? "PayPal account:" : isCurrentPeriod ? "Will be sent to PayPal account:" : "Sent to PayPal account:"}{" "}
    <span>{paypalAccount.paypal_address}</span>
  </h4>
);

const PeriodNoAccount = () => <h4>Will be sent to:</h4>;

const PeriodMissingPayoutMethod = () =>
  useLoggedInUser()?.policies.settings_payments_user.show ? (
    <h4>
      <a href={Routes.settings_payments_path()}>Add a payout method</a>
    </h4>
  ) : (
    <h4>Ask an account admin to add a payout method.</h4>
  );

// The server formats the minimum when it is defined in the seller's payout currency.
const formatMinimumPayout = (
  period: { minimum_payout_amount_cents: number; formatted_minimum_payout_amount?: string },
  { noCentsIfWhole = true }: { noCentsIfWhole?: boolean } = {},
) =>
  period.formatted_minimum_payout_amount ??
  formatPriceCentsWithCurrencySymbol("usd", period.minimum_payout_amount_cents, {
    symbolFormat: "short",
    noCentsIfWhole,
  });

function PayoutLineItem({
  title,
  price,
  className,
}: {
  title: React.ReactNode;
  price: React.ReactNode;
  className?: string;
}) {
  return (
    <div className={classNames("grid grid-flow-col justify-between gap-4", className)}>
      <h4 className="inline-flex flex-wrap gap-2 text-[length:inherit] leading-[inherit]">{title}</h4>
      <div>{price}</div>
    </div>
  );
}

const formatUsd = (cents: number) =>
  formatPriceCentsWithCurrencySymbol("usd", cents, { symbolFormat: "short", noCentsIfWhole: false });

const EarlyPayoutOffer = ({ earlyPayout, balanceCents }: { earlyPayout: EarlyPayout; balanceCents: number | null }) => {
  const isNavigating = useRouteLoading();
  const [isModalOpen, setIsModalOpen] = React.useState(false);

  const isBankPayout = earlyPayout.minimum_fee_cents != null;
  const currency = earlyPayout.payout_currency.toUpperCase();
  const unsettledCents = balanceCents == null ? 0 : balanceCents - earlyPayout.amount_cents;

  const onConfirm = () => {
    router.post(
      Routes.early_payouts_path(),
      { amount_cents: earlyPayout.amount_cents },
      {
        onStart: () => setIsModalOpen(false),
        onError: () => {
          showAlert("We couldn't request your early payout. Please try again.", "error");
        },
      },
    );
  };

  return (
    <Card asChild>
      <section aria-label="Early payout">
        <CardContent>
          <div className="flex-1 basis-64">
            <h4 className="font-bold">Need the money sooner?</h4>
            <p>
              {unsettledCents > 0 ? `${formatUsd(earlyPayout.amount_cents)} of your balance is available now. ` : null}
              You'll receive {formatUsd(earlyPayout.received_cents)} after a {formatUsd(earlyPayout.fee_cents)} fee. To
              avoid this fee, wait until your balance reaches the minimum.
            </p>
          </div>
          <Button className="max-sm:w-full" disabled={isNavigating} onClick={() => setIsModalOpen(true)}>
            Get paid early
          </Button>
        </CardContent>
        <Modal
          open={isModalOpen}
          onClose={() => setIsModalOpen(false)}
          className="sm:max-w-lg"
          footer={
            <>
              <Button onClick={() => setIsModalOpen(false)}>Cancel</Button>
              <Button color="primary" disabled={isNavigating} onClick={onConfirm}>
                Confirm early payout
              </Button>
            </>
          }
          title="Early payout"
        >
          <p>
            {isBankPayout
              ? "The money usually reaches your bank account in 2 to 7 business days."
              : "The money usually reaches your PayPal account in 1 to 3 business days."}{" "}
            You can request an early payout once every 7 days.
          </p>
          <div className="rounded-sm border border-border bg-background mobile-app:rounded-3xl mobile-app:border-transparent">
            <div className="grid gap-4 p-4">
              <PayoutLineItem title="Amount" price={formatUsd(earlyPayout.amount_cents)} />
              <PayoutLineItem
                title={
                  earlyPayout.minimum_fee_cents != null
                    ? `Early payout fee (${earlyPayout.fee_percent}%, at least ${formatUsd(earlyPayout.minimum_fee_cents)})`
                    : `Early payout fee (${earlyPayout.fee_percent}%)`
                }
                price={`-${formatUsd(earlyPayout.fee_cents)}`}
              />
            </div>
            <footer className="grid gap-2 border-t border-border p-4">
              <PayoutLineItem
                title="You'll receive"
                price={formatUsd(earlyPayout.received_cents)}
                className="text-lg"
              />
              {currency !== "USD" ? (
                <small className="text-muted">In USD, before conversion to {currency}.</small>
              ) : null}
            </footer>
          </div>
          {unsettledCents > 0 ? (
            <p>The other {formatUsd(unsettledCents)} has not settled yet. It stays in your balance.</p>
          ) : null}
        </Modal>
      </section>
    </Card>
  );
};

export default function PayoutsIndex() {
  const {
    next_payout_period_data,
    processing_payout_periods_data,
    payouts_status,
    payouts_paused_by,
    automatic_payout_hold,
    chargeback_rate_warning,
    payouts_paused_by_user,
    instant_payout,
    early_payout,
    show_instant_payouts_notice,
    tax_center_enabled,
    past_payout_period_data,
    pagination,
    scheduled_payout,
  } = usePage<PayoutsProps>().props;

  const reserveActive =
    payouts_paused_by === "system" &&
    automatic_payout_hold?.reason === "chargeback_rate" &&
    automatic_payout_hold.reserve_percent != null &&
    !payouts_paused_by_user;
  const currentHold = payouts_status === "paused" ? (reserveActive ? "reserve" : "paused") : null;

  const loggedInUser = useLoggedInUser();
  const userAgentInfo = useUserAgentInfo();
  const isNavigating = useRouteLoading();

  const [isInstantPayoutModalOpen, setIsInstantPayoutModalOpen] = React.useState(false);
  const [instantPayoutId, setInstantPayoutId] = React.useState<string>(instant_payout?.payable_balances[0]?.id ?? "");

  const instantPayoutAmountCents =
    instant_payout?.payable_balances.reduce((sum, balance) => {
      const selectedBalance = instant_payout.payable_balances.find((b) => b.id === instantPayoutId);
      return selectedBalance && balance.date <= selectedBalance.date ? sum + balance.amount_cents : sum;
    }, 0) ?? 0;

  // The fee rate comes from the backend (StripePayoutProcessor::INSTANT_PAYOUT_FEE_PERCENT)
  // so the amount previewed here always matches what the payout processor deducts.
  const instantPayoutFeeFraction = instant_payout ? instant_payout.instant_payout_fee_percent / 100 : 0;
  const instantPayoutFee = instant_payout
    ? instantPayoutAmountCents - Math.floor(instantPayoutAmountCents / (1 + instantPayoutFeeFraction))
    : 0;

  const onRequestInstantPayout = () => {
    if (!instant_payout) return;

    const selectedDate =
      instant_payout.payable_balances.find((balance) => balance.id === instantPayoutId)?.date ??
      new Date().toISOString();

    router.post(
      Routes.instant_payouts_path(),
      { date: selectedDate },
      {
        onStart: () => setIsInstantPayoutModalOpen(false),
        onError: () => {
          showAlert("Failed to initiate instant payout. Please try again.", "error");
        },
      },
    );
  };

  const loadNextPage = () => {
    router.reload({
      data: { page: pagination.page + 1 },
      only: ["past_payout_period_data", "pagination"],
      preserveUrl: true,
    });
  };

  if (!loggedInUser) return null;

  const canOpenSettings = loggedInUser.policies.settings_payments_user.show;
  // A plain link, because the mobile app only sees full page loads. It then opens its own screen, which has the Save button.
  const settingsAction = canOpenSettings ? (
    <NavigationButton href={Routes.settings_payments_path()}>
      <Cog pack="filled" className="size-5" />
      Settings
    </NavigationButton>
  ) : null;

  const earlyPayoutOffer = early_payout ? (
    <EarlyPayoutOffer
      earlyPayout={early_payout}
      balanceCents={
        next_payout_period_data?.status === "not_payable" ? (next_payout_period_data.balance_cents ?? null) : null
      }
    />
  ) : null;

  const bulkExportAction = loggedInUser.policies.balance.export ? <ExportPayoutsPopover /> : null;

  return (
    <div>
      <PageHeader
        title="Payouts"
        // What PeriodEmpty is shown for: nothing paid, nothing on its way, nothing to pay.
        empty={
          past_payout_period_data.length === 0 &&
          processing_payout_periods_data.length === 0 &&
          next_payout_period_data?.status === "not_payable" &&
          !next_payout_period_data.balance_cents
        }
        actions={
          settingsAction || bulkExportAction ? (
            <>
              {settingsAction}
              {bulkExportAction}
            </>
          ) : undefined
        }
      >
        {tax_center_enabled ? (
          <Tabs>
            <Tab isSelected asChild>
              <Link href={Routes.balance_path()}>Payouts</Link>
            </Tab>
            <Tab isSelected={false} asChild>
              <Link href={Routes.tax_center_path()}>Taxes</Link>
            </Tab>
          </Tabs>
        ) : null}
      </PageHeader>
      <div className="space-y-8 p-4 md:p-8 mobile-app:space-y-4">
        {scheduled_payout ? (
          <Alert variant="info" role="status">
            <p>
              {scheduled_payout.action === "payout" ? (
                scheduled_payout.status === "executed" ? (
                  <>
                    Your balance
                    {scheduled_payout.payout_amount_cents != null
                      ? ` of ${formatPriceCentsWithCurrencySymbol("usd", scheduled_payout.payout_amount_cents, { symbolFormat: "short", noCentsIfWhole: false })}`
                      : ""}{" "}
                    has been paid out.
                  </>
                ) : (
                  <>
                    Your balance
                    {scheduled_payout.payout_amount_cents != null
                      ? ` of ${formatPriceCentsWithCurrencySymbol("usd", scheduled_payout.payout_amount_cents, { symbolFormat: "short", noCentsIfWhole: false })}`
                      : ""}{" "}
                    is scheduled for payout on{" "}
                    <strong>{new Date(scheduled_payout.scheduled_at).toLocaleDateString()}</strong>.
                    {scheduled_payout.status === "flagged" &&
                      " Your payout is under review. Please contact support for details."}
                  </>
                )
              ) : scheduled_payout.action === "refund" ? (
                scheduled_payout.status === "executed" ? (
                  <>Your unpaid sales have been refunded to buyers.</>
                ) : (
                  <>
                    Your balance will not be paid out. Unpaid sales are scheduled to be refunded to buyers on{" "}
                    <strong>{new Date(scheduled_payout.scheduled_at).toLocaleDateString()}</strong>.
                  </>
                )
              ) : (
                <>
                  Your balance is on hold. Please <a href="mailto:support@gumroad.com">contact support</a> for details.
                </>
              )}
            </p>
          </Alert>
        ) : null}
        {!instant_payout ? (
          show_instant_payouts_notice && canOpenSettings ? (
            <Alert variant="info" role="status">
              <p>
                To enable <strong>instant</strong> payouts,{" "}
                <a href={Routes.settings_payments_path()}>update your payout method</a> to one of the{" "}
                <a href="https://docs.stripe.com/payouts/instant-payouts-banks">
                  supported bank accounts or debit cards
                </a>
                .
              </p>
            </Alert>
          ) : null
        ) : instant_payout.payable_amount_cents >= MINIMUM_INSTANT_PAYOUT_AMOUNT_CENTS ? (
          <Alert variant="info" role="status">
            <div>
              <b>
                You have{" "}
                {formatPriceCentsWithCurrencySymbol("usd", instant_payout.payable_amount_cents, {
                  symbolFormat: "short",
                  noCentsIfWhole: false,
                })}{" "}
                available for instant payout:
              </b>{" "}
              No need to wait—get paid now!
              <div className="mobile-app:mt-4!" style={{ marginTop: "var(--spacer-3)" }}>
                {instant_payout.payable_balances.some(
                  (balance) => balance.amount_cents > MAXIMUM_INSTANT_PAYOUT_AMOUNT_CENTS,
                ) ? (
                  <p>
                    One day's earnings are over $9,999, the instant payout limit. We'll send them with your{" "}
                    {instant_payout.standard_payout_frequency} payout.
                    {instant_payout.payout_frequency === "daily"
                      ? " Daily instant payouts pause while your balance is over $9,999."
                      : null}
                  </p>
                ) : (
                  <Button
                    size="sm"
                    color="primary"
                    aria-label="Get paid now"
                    onClick={() => setIsInstantPayoutModalOpen(true)}
                  >
                    Get paid!
                  </Button>
                )}
              </div>
            </div>
            <Modal
              open={isInstantPayoutModalOpen}
              onClose={() => setIsInstantPayoutModalOpen(false)}
              footer={
                <>
                  <Button onClick={() => setIsInstantPayoutModalOpen(false)}>Cancel</Button>
                  <Button color="primary" disabled={isNavigating} onClick={onRequestInstantPayout}>
                    Get paid!
                  </Button>
                </>
              }
              title="Instant payout"
            >
              <p>
                You can request instant payouts 24/7, including weekends and holidays. Funds typically appear in your
                bank account within 30 minutes, though some payouts may take longer to be credited.
              </p>
              <Fieldset>
                <Label htmlFor="instant-payout-date">Pay out balance up to</Label>
                <InputGroup className="cursor-pointer pr-0">
                  <Calendar className="size-5" />
                  <Select
                    id="instant-payout-date"
                    value={instantPayoutId}
                    onChange={(e) => setInstantPayoutId(e.target.value)}
                    wrapperClassName="flex-1"
                    className="border-none outline-none"
                  >
                    {instant_payout.payable_balances.map((balance) => (
                      <option key={balance.id} value={balance.id}>
                        {parseISO(balance.date).toLocaleDateString(userAgentInfo.locale, {
                          month: "long",
                          day: "numeric",
                          year: "numeric",
                        })}
                      </option>
                    ))}
                  </Select>
                </InputGroup>
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>Payout details</FieldsetTitle>
                <div className="rounded-sm border border-border bg-background not-first:border-t mobile-app:rounded-3xl mobile-app:border-transparent">
                  <div className="grid gap-4 p-4">
                    <div className="grid grid-flow-col justify-between gap-4">
                      <h4 className="inline-flex flex-wrap gap-2">Sent to</h4>
                      <div>
                        {instant_payout.bank_account_type === "CARD" ? (
                          <p>
                            <span>
                              {instant_payout.routing_number} {instant_payout.account_number}
                            </span>
                          </p>
                        ) : (
                          <div>
                            {instant_payout.bank_name ? <p className="text-right">{instant_payout.bank_name}</p> : null}
                            <p className="text-right">
                              Routing number: <span>{instant_payout.routing_number}</span>
                            </p>
                            <p className="text-right">
                              Account: <span>{instant_payout.account_number}</span>
                            </p>
                          </div>
                        )}
                      </div>
                    </div>
                    <PayoutLineItem
                      title="Amount"
                      price={`$${formatPriceCentsWithoutCurrencySymbol("usd", instantPayoutAmountCents)}`}
                    />
                    <PayoutLineItem
                      title={`Instant payout fee (${instant_payout.instant_payout_fee_percent}%)`}
                      price={`-$${formatPriceCentsWithoutCurrencySymbol("usd", instantPayoutFee)}`}
                    />
                  </div>
                  <footer className="grid gap-4 border-t border-border p-4">
                    <PayoutLineItem
                      title="You'll receive"
                      price={`$${formatPriceCentsWithoutCurrencySymbol("usd", instantPayoutAmountCents - instantPayoutFee)}`}
                      className="text-lg"
                    />
                  </footer>
                </div>
                {instantPayoutAmountCents > MAXIMUM_INSTANT_PAYOUT_AMOUNT_CENTS ? (
                  <Alert variant="info" role="status">
                    Your balance exceeds the maximum amount for a single instant payout, so we'll automatically split
                    your balance into multiple payouts.
                  </Alert>
                ) : null}
              </Fieldset>
            </Modal>
          </Alert>
        ) : instant_payout.unpaid_amount_cents > 0 ? (
          <Alert variant="info" role="status">
            <div>
              <b>
                You have{" "}
                {formatPriceCentsWithCurrencySymbol("usd", instant_payout.unpaid_amount_cents, {
                  symbolFormat: "short",
                  noCentsIfWhole: false,
                })}{" "}
                that hasn't settled yet.
              </b>{" "}
              Instant payout will be available here as soon as at least $1 of that balance clears, usually within a few
              days.
              <div className="mobile-app:mt-4!" style={{ marginTop: "var(--spacer-3)" }}>
                <Button size="sm" color="primary" aria-label="Get paid now" disabled>
                  Get paid!
                </Button>
              </div>
            </div>
          </Alert>
        ) : null}
        {payouts_status === "paused" ? (
          <Alert variant="warning" role="status">
            <p>
              {payouts_paused_by === "stripe" ? (
                <strong>
                  {canOpenSettings ? (
                    <>
                      Your payouts are currently paused by Stripe. Please check your{" "}
                      <a href={Routes.settings_payments_path()}>Payment Settings</a> for any verification requirements.
                    </>
                  ) : (
                    "Stripe paused payouts. Ask an account admin to check the verification requirements."
                  )}
                </strong>
              ) : payouts_paused_by === "admin" ? (
                <strong>Your payouts have been paused by Gumroad.</strong>
              ) : payouts_paused_by === "system" && automatic_payout_hold ? (
                <AutomaticPayoutHoldNotice
                  hold={automatic_payout_hold}
                  pausedByUser={payouts_paused_by_user}
                  pauseCheckedOn={
                    next_payout_period_data?.status === "paused"
                      ? (next_payout_period_data.pause_checked_on ?? null)
                      : null
                  }
                  settings={canOpenSettings ? "link" : "read_only"}
                />
              ) : payouts_paused_by === "system" ? (
                <strong>
                  Your payouts have been automatically paused for a security review and will be resumed once the review
                  completes.
                </strong>
              ) : (
                <strong>
                  {canOpenSettings ? (
                    <>
                      You have paused your payouts. Please go to{" "}
                      <a href={Routes.settings_payments_path()}>Payment Settings</a> to resume payouts.
                    </>
                  ) : (
                    "Payouts are paused. Ask an account admin to change the payout settings."
                  )}
                </strong>
              )}
            </p>
          </Alert>
        ) : null}
        {chargeback_rate_warning ? (
          <Alert variant="warning" role="status">
            <ChargebackRateWarningNotice warning={chargeback_rate_warning} />
          </Alert>
        ) : null}
        {next_payout_period_data != null ? (
          next_payout_period_data.stripe_connect_routing_active ? (
            <Alert variant="info" role="status">
              <p>For Stripe Connect users, all future payouts will be deposited directly to your Stripe account</p>
            </Alert>
          ) : (
            <section className="grid gap-4">
              {next_payout_period_data.payout_note &&
              !["processing", "paused"].includes(next_payout_period_data.status) ? (
                <Alert variant="info" role="status">
                  <p>{next_payout_period_data.payout_note}</p>
                </Alert>
              ) : null}
              {next_payout_period_data.status === "not_payable" ? (
                // A seller can hold more than the minimum while only part of it has settled by the
                // payout's cut-off. Telling them to "reach $100" then is wrong, so name the settled
                // amount and say when the rest goes out.
                next_payout_period_data.settled_balance_cents != null && !next_payout_period_data.payout_note ? (
                  <Alert variant="info" role="status">
                    <p>
                      Your balance is{" "}
                      {formatPriceCentsWithCurrencySymbol("usd", next_payout_period_data.balance_cents ?? 0, {
                        symbolFormat: "short",
                        noCentsIfWhole: false,
                      })}
                      , but only{" "}
                      {formatPriceCentsWithCurrencySymbol("usd", next_payout_period_data.settled_balance_cents, {
                        symbolFormat: "short",
                        noCentsIfWhole: false,
                      })}{" "}
                      had settled by your next payout date — below the {formatMinimumPayout(next_payout_period_data)}{" "}
                      minimum. The rest will be paid out once it settles.
                    </p>
                  </Alert>
                ) : next_payout_period_data.balance_cents != null &&
                  next_payout_period_data.balance_cents > 0 &&
                  next_payout_period_data.balance_cents < next_payout_period_data.minimum_payout_amount_cents ? (
                  <Alert variant="info" role="status">
                    <p>
                      Your balance is{" "}
                      {formatPriceCentsWithCurrencySymbol("usd", next_payout_period_data.balance_cents, {
                        symbolFormat: "short",
                        noCentsIfWhole: false,
                      })}
                      , below the {formatMinimumPayout(next_payout_period_data)} minimum
                      {next_payout_period_data.skipped_payout_date != null
                        ? ` — so your ${next_payout_period_data.skipped_payout_date} payout was skipped`
                        : ""}
                      . You'll be paid out automatically once{" "}
                      {next_payout_period_data.formatted_minimum_payout_amount != null
                        ? "you reach it"
                        : `your balance reaches ${formatMinimumPayout(next_payout_period_data)}`}
                      .
                    </p>
                  </Alert>
                ) : past_payout_period_data.length > 0 ? (
                  <Alert variant="info" role="status">
                    <p>
                      Reach a balance of at least {formatMinimumPayout(next_payout_period_data)} to be paid out for your
                      sales.
                    </p>
                  </Alert>
                ) : (
                  <PeriodEmpty canOpenSettings={canOpenSettings} />
                )
              ) : (
                <Period payoutPeriodData={next_payout_period_data} currentHold={currentHold} />
              )}
              {earlyPayoutOffer}
            </section>
          )
        ) : (
          earlyPayoutOffer
        )}
        {processing_payout_periods_data.length > 0 ? (
          <section>
            <section className="flex flex-col gap-4">
              {processing_payout_periods_data.map((processingPayoutPeriodData, idx) => (
                <Period key={idx} payoutPeriodData={processingPayoutPeriodData} />
              ))}
            </section>
          </section>
        ) : null}
        {past_payout_period_data.length > 0 ? (
          <>
            <section>
              <h2 className="mobile-app:mb-2">Past payouts</h2>
              <section className="flex flex-col gap-4">
                {past_payout_period_data.map((payoutPeriodData, idx) => (
                  <Period key={idx} payoutPeriodData={payoutPeriodData} />
                ))}
              </section>
            </section>
            {pagination.page < pagination.pages ? (
              <Button color="primary" onClick={loadNextPage} disabled={isNavigating}>
                Show older payouts
              </Button>
            ) : null}
          </>
        ) : null}
      </div>
    </div>
  );
}
