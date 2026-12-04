import { usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { asyncVoid } from "$app/utils/promise";
import { request } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { showAlert } from "$app/components/server-components/Alert";

type Tier = { id: string; percent_off: number; max_purchase_count: number };
type Props = { tiers: Tier[]; default_starts_at: string; duration_hours: number };
type Plan = {
  tier: string;
  percent_off: number;
  code: string;
  valid_at: string;
  expires_at: string;
  max_purchase_count: number;
  email_subject: string;
  email_body: string;
};

const post = (path: string, data: Record<string, unknown>) =>
  request({ method: "POST", url: path, accept: "json", data });

function FlashSaleNew() {
  const { tiers, default_starts_at, duration_hours } = cast<Props>(usePage().props);
  const [tier, setTier] = React.useState<string | null>(null);
  const [plan, setPlan] = React.useState<Plan | null>(null);
  const [busy, setBusy] = React.useState(false);

  const pickTier = asyncVoid(async (id: string) => {
    setTier(id);
    const response = await post(Routes.preview_checkout_flash_sale_path(), { tier: id, starts_at: default_starts_at });
    const json = cast<Plan & { error_message?: string }>(await response.json());
    if (response.ok) setPlan(json);
    else showAlert(json.error_message ?? "Something went wrong.", "error");
  });

  const send = asyncVoid(async () => {
    if (!plan || !tier) return;
    setBusy(true);
    const response = await post(Routes.checkout_flash_sale_path(), {
      tier,
      starts_at: plan.valid_at,
      code: plan.code,
      max_purchase_count: plan.max_purchase_count,
      email_subject: plan.email_subject,
      email_body: plan.email_body,
    });
    const json = cast<{ success: boolean; error_message?: string }>(await response.json());
    setBusy(false);
    if (json.success) {
      showAlert("Flash sale scheduled.", "success");
      window.location.href = Routes.checkout_discounts_path();
    } else showAlert(json.error_message ?? "Something went wrong.", "error");
  });

  return (
    <div className="flex flex-col gap-4 p-4">
      <h1>Flash sale ({duration_hours} hours)</h1>
      <div role="group" className="flex gap-2">
        {tiers.map((t) => (
          <Button key={t.id} color={t.id === tier ? "accent" : undefined} onClick={() => pickTier(t.id)}>
            {t.percent_off}% off
          </Button>
        ))}
      </div>
      {plan ? (
        <section className="flex flex-col gap-2">
          <p>
            Code <strong>{plan.code}</strong> applies automatically from {new Date(plan.valid_at).toLocaleString()} to{" "}
            {new Date(plan.expires_at).toLocaleString()}, limited to {plan.max_purchase_count} purchases.
          </p>
          <label>
            Email subject
            <input value={plan.email_subject} onChange={(e) => setPlan({ ...plan, email_subject: e.target.value })} />
          </label>
          <label>
            Email body
            <textarea value={plan.email_body} onChange={(e) => setPlan({ ...plan, email_body: e.target.value })} />
          </label>
          <Button color="accent" disabled={busy} onClick={send}>
            Schedule sale and email
          </Button>
        </section>
      ) : null}
    </div>
  );
}

export default FlashSaleNew;
