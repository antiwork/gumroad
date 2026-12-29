import { usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { formatDate } from "$app/utils/date";
import { asyncVoid } from "$app/utils/promise";
import { request } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { useSectionImageUploadSettings } from "$app/components/Profile/EditSections";
import { ImageUploadSettingsContext, RichTextEditor } from "$app/components/RichTextEditor";
import { showAlert } from "$app/components/server-components/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Input } from "$app/components/ui/Input";
import { Label } from "$app/components/ui/Label";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Radio } from "$app/components/ui/Radio";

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
  // The editor owns its document; seeding it from `plan` on every keystroke would reset the
  // document (and the cursor) on each one. It is seeded once, when a tier's plan arrives.
  const [bodySeed, setBodySeed] = React.useState("");
  const imageSettings = useSectionImageUploadSettings();
  // A preview answers async; two quick tier clicks can land out of order, and the later click's
  // plan must win. Each request carries its number and a stale answer is dropped.
  const previewSeq = React.useRef(0);

  const pickTier = asyncVoid(async (id: string) => {
    const seq = ++previewSeq.current;
    setTier(id);
    const response = await post(Routes.preview_checkout_flash_sale_path(), { tier: id, starts_at: default_starts_at });
    const json = cast<Plan & { error_message?: string }>(await response.json());
    if (seq !== previewSeq.current) return;
    if (response.ok) {
      setPlan(json);
      setBodySeed(json.email_body);
    } else showAlert(json.error_message ?? "Something went wrong.", "error");
  });

  const send = asyncVoid(async () => {
    if (!plan || !tier) return;
    setBusy(true);
    try {
      const response = await post(Routes.checkout_flash_sale_path(), {
        tier,
        starts_at: plan.valid_at,
        code: plan.code,
        max_purchase_count: plan.max_purchase_count,
        email_subject: plan.email_subject,
        email_body: plan.email_body,
      });
      const json = cast<{ success: boolean; error_message?: string }>(await response.json());
      if (json.success) {
        showAlert("Flash sale scheduled.", "success");
        window.location.href = Routes.checkout_discounts_path();
        return;
      }
      // The server rolls the discount code back when the email cannot be scheduled, so a failure leaves nothing behind.
      showAlert(`Nothing was created. ${json.error_message ?? "Try again."}`, "error");
    } catch {
      showAlert("Nothing was created. Check your connection and try again.", "error");
    }
    setBusy(false);
  });

  return (
    <div>
      <PageHeader
        className="max-sm:sticky max-sm:top-0 max-sm:z-10 max-sm:bg-body"
        title="Flash sale"
        actions={
          <>
            {plan ? <span className="text-muted">Starts {formatDate(new Date(plan.valid_at))}</span> : null}
            <Button color="accent" disabled={!plan || busy} onClick={send}>
              Schedule sale and email
            </Button>
          </>
        }
      />
      <div className="p-4 md:p-8">
        <div className="grid gap-8">
          <div className="grid gap-2">
            <div>
              <strong>Every product in your store goes on sale. You cannot leave one out.</strong> To discount only some
              products, create a discount code instead.
            </div>
            <div>
              The sale runs for {duration_hours} hours with a discount code that applies automatically at checkout, and
              your audience gets an email when it starts. Nothing is created until you send it.
            </div>
          </div>
          <Fieldset role="group">
            <FieldsetTitle>
              <div>Discount</div>
            </FieldsetTitle>
            <Card>
              {tiers.map((t) => (
                <CardContent key={t.id}>
                  <Label htmlFor={`${t.id}-tier`} className="w-full">
                    {t.percent_off}% off
                    <Radio
                      wrapperClassName="ml-auto"
                      id={`${t.id}-tier`}
                      name="tier"
                      checked={t.id === tier}
                      onChange={() => pickTier(t.id)}
                    />
                  </Label>
                </CardContent>
              ))}
            </Card>
          </Fieldset>
          {plan ? (
            <>
              <Fieldset>
                <FieldsetTitle>
                  <div>Sale window</div>
                </FieldsetTitle>
                <FieldsetDescription>
                  {formatDate(new Date(plan.valid_at))} to {formatDate(new Date(plan.expires_at))}. The code{" "}
                  <strong>{plan.code}</strong> applies automatically for that window, up to {plan.max_purchase_count}{" "}
                  purchases.
                </FieldsetDescription>
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>
                  <Label htmlFor="flash-sale-subject">Email subject</Label>
                </FieldsetTitle>
                <Input
                  id="flash-sale-subject"
                  type="text"
                  maxLength={255}
                  value={plan.email_subject}
                  onChange={(e) => setPlan({ ...plan, email_subject: e.target.value })}
                />
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>
                  <div>Email body</div>
                </FieldsetTitle>
                <FieldsetDescription>Sent to your audience when the sale starts.</FieldsetDescription>
                <ImageUploadSettingsContext.Provider value={imageSettings}>
                  <RichTextEditor
                    className="textarea block w-full rounded border border-border bg-background px-4 py-3 text-foreground placeholder:text-muted focus-within:outline-2 focus-within:outline-offset-0 focus-within:outline-accent"
                    ariaLabel="Email body"
                    placeholder="Write a short message about the sale..."
                    initialValue={bodySeed}
                    onChange={(email_body) => setPlan((prev) => (prev ? { ...prev, email_body } : prev))}
                  />
                </ImageUploadSettingsContext.Provider>
              </Fieldset>
            </>
          ) : null}
        </div>
      </div>
    </div>
  );
}

export default FlashSaleNew;
