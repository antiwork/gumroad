import * as React from "react";

import type { AutomaticPayoutHold } from "$app/components/Payouts";

export const AutomaticPayoutHoldNotice = ({
  hold,
  pausedByUser,
  settings,
  pauseCheckedOn,
}: {
  hold: AutomaticPayoutHold;
  pausedByUser: boolean;
  pauseCheckedOn?: string | null;
  settings: "here" | "link" | "read_only";
}) => {
  if (hold.reason === "failed_payout") {
    if (hold.bank_update_received) {
      return (
        <>
          We received your bank update for review. Payouts remain paused. You don’t need to enter the same details
          again.
          {pausedByUser ? " Your Pause payouts switch is also on." : null}{" "}
          <a href="mailto:support@gumroad.com">Contact Gumroad support</a> if you have questions or didn’t make this
          change.
        </>
      );
    }

    return (
      <>
        We paused your payouts after a payout failed. <a href="mailto:support@gumroad.com">Contact Gumroad support</a>{" "}
        so we can check what happened.
      </>
    );
  }

  const progress = hold.progress ? (
    <span className="mt-2 block text-sm">
      {hold.progress.volume == null ? (
        <>No sales counted toward your chargeback rate in the last {hold.progress.window_days} days.</>
      ) : (
        <>
          Your chargeback rate is <b>{hold.progress.volume}</b> by sales value over the last {hold.progress.window_days}{" "}
          days.
        </>
      )}{" "}
      Our daily check must show <b>{hold.limit_percent}% or less</b> before we lift the{" "}
      {hold.reserve_percent == null ? "hold" : "reserve"}.
    </span>
  ) : null;

  if (hold.reserve_percent == null) {
    return (
      <>
        {progress
          ? "We paused all payouts."
          : `We paused all payouts because your chargeback rate exceeded ${hold.limit_percent}%.`}
        {pausedByUser ? " The Pause payouts switch is also on." : null}{" "}
        <a href="mailto:support@gumroad.com">Contact Gumroad support</a> if you have questions.
        {progress}
      </>
    );
  }

  if (!pausedByUser) {
    return progress ? (
      <>
        We hold <b>{hold.reserve_percent}% in reserve</b> for chargebacks. {progress}
      </>
    ) : (
      <>
        We hold {hold.reserve_percent}% in reserve because your chargeback rate exceeded {hold.limit_percent}%. You can
        still receive eligible payouts.
      </>
    );
  }

  return (
    <>
      {pauseCheckedOn ? (
        <>
          When we checked on {pauseCheckedOn}, <b>Pause payouts</b> was on.{" "}
        </>
      ) : settings === "read_only" ? (
        "All payouts are paused. "
      ) : (
        "You paused all payouts. "
      )}
      {settings === "read_only" ? (
        <>
          Ask an account admin to turn off <b>Pause payouts</b> to allow eligible payouts.{" "}
        </>
      ) : (
        <>
          To allow eligible payouts, turn off <b>Pause payouts</b>{" "}
          {settings === "link" ? (
            <>
              in <a href={Routes.settings_payments_path()}>Payment settings</a>
            </>
          ) : (
            "below"
          )}{" "}
          and select <b>Update settings</b>.{" "}
        </>
      )}
      The {hold.reserve_percent}% chargeback reserve will still apply.
      {progress}
    </>
  );
};
