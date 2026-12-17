import * as React from "react";

import type { AutomaticPayoutHold } from "$app/components/Payouts";

export const AutomaticPayoutHoldNotice = ({
  hold,
  pausedByUser,
  settings,
  skippedPayoutDate,
}: {
  hold: AutomaticPayoutHold;
  pausedByUser: boolean;
  skippedPayoutDate?: string | null;
  settings: "here" | "link" | "read_only";
}) => {
  if (hold.reason === "failed_payout") {
    return (
      <>
        We paused your payouts after a payout failed. <a href="mailto:support@gumroad.com">Contact Gumroad support</a>{" "}
        so we can check what happened.
      </>
    );
  }

  if (hold.reserve_percent == null) {
    return (
      <>
        We paused all payouts because your chargeback rate exceeded {hold.limit_percent}%.
        {pausedByUser ? " The Pause payouts switch is also on." : null}{" "}
        <a href="mailto:support@gumroad.com">Contact Gumroad support</a> if you have questions.
      </>
    );
  }

  if (!pausedByUser) {
    return (
      <>
        We hold {hold.reserve_percent}% of your balance in reserve because your chargeback rate exceeded{" "}
        {hold.limit_percent}%. You can still receive eligible payouts.
      </>
    );
  }

  return (
    <>
      {skippedPayoutDate ? (
        <>
          <b>Pause payouts</b> was on during the {skippedPayoutDate} payout run.{" "}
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
    </>
  );
};
