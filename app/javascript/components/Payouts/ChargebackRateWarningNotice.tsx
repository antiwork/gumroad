import * as React from "react";

import type { ChargebackRateWarning } from "$app/components/Payouts";

export const ChargebackRateWarningNotice = ({ warning }: { warning: ChargebackRateWarning }) => (
  <>
    Your chargeback rate is <b>{warning.volume}</b> by sales value over the last {warning.window_days} days. If it is{" "}
    <b>above {warning.limit_percent}%</b> when a buyer opens a new dispute, we will{" "}
    {warning.reserve_percent == null
      ? "pause all payouts"
      : `hold ${warning.reserve_percent}% of your balance in reserve`}
    .{" "}
    <a
      href="/help/article/134-how-does-gumroad-handle-chargebacks#How-Can-I-Lower-My-Chargeback-Rate--Xm9k2"
      target="_blank"
      rel="noreferrer"
    >
      See how to lower your rate
    </a>
    .
  </>
);
