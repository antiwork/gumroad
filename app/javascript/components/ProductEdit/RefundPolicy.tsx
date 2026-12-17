import * as React from "react";

import { OtherRefundPolicy } from "$app/data/products/other_refund_policies";
import { assertDefined } from "$app/utils/assert";

import { Button } from "$app/components/Button";
import { Dropdown } from "$app/components/Dropdown";
import { Modal } from "$app/components/Modal";
import { Popover, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Select } from "$app/components/Select";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Label } from "$app/components/ui/Label";
import { Select as FormSelect } from "$app/components/ui/Select";
import { Switch } from "$app/components/ui/Switch";
import { Textarea } from "$app/components/ui/Textarea";
import { useUserAgentInfo } from "$app/components/UserAgent";

export type RefundPolicy = {
  allowed_refund_periods_in_days: { key: number; value: string }[];
  max_refund_period_in_days: number;
  fine_print_enabled: boolean;
  fine_print: string | null;
  refund_approval_required: boolean;
  title: string;
};

export type PreviewRefundPolicy = { title: string; fine_print: string | null; updated_at: string };

// Mirrors ProductPresenter::ProductProps#refund_policy_props so a preview shows exactly
// what the product page renders: the account policy, else the product's own, else nothing.
export const previewRefundPolicy = ({
  sellerRefundPolicyEnabled,
  sellerRefundPolicy,
  productRefundPolicyEnabled,
  productRefundPolicy,
}: {
  sellerRefundPolicyEnabled: boolean;
  sellerRefundPolicy: Pick<RefundPolicy, "title" | "fine_print">;
  productRefundPolicyEnabled: boolean;
  productRefundPolicy: RefundPolicy;
}): PreviewRefundPolicy | null => {
  if (sellerRefundPolicyEnabled) {
    return { title: sellerRefundPolicy.title, fine_print: sellerRefundPolicy.fine_print ?? "", updated_at: "" };
  }
  if (!productRefundPolicyEnabled) return null;

  return {
    title:
      productRefundPolicy.allowed_refund_periods_in_days.find(
        ({ key }) => key === productRefundPolicy.max_refund_period_in_days,
      )?.value ?? "",
    fine_print: productRefundPolicy.fine_print ?? "",
    updated_at: "",
  };
};

export const RefundPolicySelector = ({
  refundPolicy,
  setRefundPolicy,
  refundPolicies,
  isEnabled,
  setIsEnabled,
  setShowPreview,
}: {
  refundPolicy: RefundPolicy;
  setRefundPolicy: (refundPolicy: RefundPolicy) => void;
  refundPolicies: OtherRefundPolicy[];
  isEnabled: boolean;
  setIsEnabled: (isEnabled: boolean) => void;
  setShowPreview: (showingPreview: boolean) => void;
}) => {
  const [selectedRefundPolicyId, setSelectedRefundPolicyId] = React.useState<string | null>(null);

  const uid = React.useId();

  return (
    <Details open={isEnabled}>
      <DetailsToggle chevronPosition="none" className="mb-0">
        <Switch
          checked={isEnabled}
          onChange={(e) => setIsEnabled(e.target.checked)}
          label={
            <>
              Specify a refund policy for this product{" "}
              <a href="/help/article/335-custom-refund-policy" target="_blank" rel="noreferrer">
                Learn more
              </a>
            </>
          }
        />
      </DetailsToggle>
      {/* A click on the row outside the switch opens the native <details> without turning the
          policy on; the terms only apply while it is on, so show them only then. */}
      {isEnabled ? (
        <Dropdown className="flex flex-col gap-4">
          <Fieldset>
            <FieldsetTitle className="flex justify-between">
              <Label htmlFor={`${uid}-max-refund-period-in-days`}>Refund period</Label>
              {refundPolicies.length > 0 ? (
                <Popover>
                  <PopoverTrigger className="underline">Copy from other products</PopoverTrigger>
                  <PopoverContent>
                    <div className="flex w-80 max-w-full flex-col gap-4 font-normal">
                      <Select
                        options={refundPolicies.map(({ id, product_name: label }) => ({ id, label }))}
                        isMulti={false}
                        placeholder="Select a product"
                        onChange={(option) => setSelectedRefundPolicyId(option?.id ?? null)}
                      />
                      <PopoverClose asChild>
                        <Button
                          color="primary"
                          disabled={selectedRefundPolicyId === null}
                          onClick={() => {
                            const otherRefundPolicy = refundPolicies.find(({ id }) => id === selectedRefundPolicyId);
                            if (otherRefundPolicy) {
                              setRefundPolicy({
                                ...refundPolicy,
                                title: otherRefundPolicy.title,
                                fine_print: otherRefundPolicy.fine_print,
                                max_refund_period_in_days: otherRefundPolicy.max_refund_period_in_days,
                              });
                            }
                          }}
                        >
                          Copy
                        </Button>
                      </PopoverClose>
                    </div>
                  </PopoverContent>
                </Popover>
              ) : null}
            </FieldsetTitle>
            <FormSelect
              id={`${uid}-max-refund-period-in-days`}
              value={refundPolicy.max_refund_period_in_days}
              onChange={(evt) => {
                const maxRefundPeriodInDays = Number(evt.target.value);
                const title = refundPolicy.allowed_refund_periods_in_days.find(
                  ({ key }) => key === maxRefundPeriodInDays,
                )?.value;
                setRefundPolicy({
                  ...refundPolicy,
                  max_refund_period_in_days: maxRefundPeriodInDays,
                  title: assertDefined(title),
                });
              }}
            >
              {refundPolicy.allowed_refund_periods_in_days.map(({ key, value }) => (
                <option key={key} value={key}>
                  {value}
                </option>
              ))}
            </FormSelect>
          </Fieldset>
          <Fieldset>
            <FieldsetTitle>
              <Label htmlFor={`${uid}-refund-policy-fine-print`}>Fine print (optional)</Label>
            </FieldsetTitle>
            <Textarea
              id={`${uid}-refund-policy-fine-print`}
              maxLength={3000}
              rows={10}
              value={refundPolicy.fine_print || ""}
              onChange={(evt) => setRefundPolicy({ ...refundPolicy, fine_print: evt.target.value })}
              onMouseEnter={() => setShowPreview(true)}
              onMouseLeave={() => setShowPreview(false)}
            />
          </Fieldset>
          <Fieldset>
            <Switch
              checked={refundPolicy.refund_approval_required}
              onChange={(evt) => setRefundPolicy({ ...refundPolicy, refund_approval_required: evt.target.checked })}
              label="Ask me before support refunds a sale"
            />
            <FieldsetDescription>
              When a buyer asks Gumroad support for a refund, we send the request to you first. Refund it from the sale
              page. If you don't answer within 2 business days, support may refund it inside your refund policy.
            </FieldsetDescription>
          </Fieldset>
        </Dropdown>
      ) : null}
    </Details>
  );
};

export const RefundPolicyModalPreview = ({ refundPolicy, open }: { refundPolicy: RefundPolicy; open: boolean }) => {
  const userAgentInfo = useUserAgentInfo();
  return (
    <Modal
      open={!!refundPolicy.fine_print && open}
      title={refundPolicy.title}
      modal={false}
      usePortal={false}
      footer={`Last updated ${new Date().toLocaleString(userAgentInfo.locale, { dateStyle: "medium" })}`}
    >
      <div style={{ whiteSpace: "pre-wrap" }}>{refundPolicy.fine_print}</div>
    </Modal>
  );
};
