import { useForm, usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";

import { BundleEditLayout } from "$app/components/BundleEdit/Layout";
import { ReceiptPreview, useReceiptPreviewRequest } from "$app/components/ProductEdit/ReceiptPreview";
import { CustomReceiptTextInput } from "$app/components/ProductEdit/ReceiptTab/CustomReceiptTextInput";
import { CustomViewContentButtonTextInput } from "$app/components/ProductEdit/ReceiptTab/CustomViewContentButtonTextInput";
import { PublishSchedule } from "$app/components/PublishScheduleCard";
import { Fieldset, FieldsetDescription } from "$app/components/ui/Fieldset";
import { Switch } from "$app/components/ui/Switch";

type ReceiptPageProps = {
  bundle: {
    name: string;
    custom_permalink: string | null;
    is_published: boolean;
    publish_schedule?: PublishSchedule | null;
    can_create_publish_schedule?: boolean;
  };
  id: string;
  unique_permalink: string;
  combined_receipt_enabled: boolean;
  custom_view_content_button_text: string | null;
  custom_view_content_button_text_max_length: number;
  custom_receipt_text: string | null;
  custom_receipt_text_max_length: number;
  receipt_email_from: string;
};

type ReceiptFormData = {
  combined_receipt_enabled: boolean;
  custom_view_content_button_text: string | null;
  custom_receipt_text: string | null;
  unpublish?: boolean;
  redirect_to?: string;
};

export default function BundlesReceiptEdit() {
  const props = cast<ReceiptPageProps>(usePage().props);
  const { bundle, id, unique_permalink } = props;
  const descriptionId = React.useId();

  const form = useForm<ReceiptFormData>({
    combined_receipt_enabled: props.combined_receipt_enabled,
    custom_view_content_button_text: props.custom_view_content_button_text,
    custom_receipt_text: props.custom_receipt_text,
  });

  const { subject, html } = useReceiptPreviewRequest({
    uniquePermalink: unique_permalink,
    combined_receipt_enabled: form.data.combined_receipt_enabled,
    custom_view_content_button_text: form.data.custom_view_content_button_text,
    custom_receipt_text: form.data.custom_receipt_text,
  });

  const submitForm = (additionalData: Partial<ReceiptFormData> = {}) => {
    if (form.processing) return;
    form.transform((data) => ({ ...data, ...additionalData }));
    form.put(Routes.bundle_receipt_path(id), { preserveScroll: true });
  };

  const saveBeforeNavigate = (targetPath: string) => {
    if (!form.isDirty) return false;
    submitForm({ redirect_to: targetPath });
    return true;
  };

  return (
    <BundleEditLayout
      id={id}
      name={bundle.name}
      customPermalink={bundle.custom_permalink}
      uniquePermalink={unique_permalink}
      isPublished={bundle.is_published}
      publishSchedule={bundle.publish_schedule ?? null}
      canCreatePublishSchedule={bundle.can_create_publish_schedule ?? false}
      receiptTabEnabled
      receiptEmail={{ from: props.receipt_email_from, subject }}
      preview={<ReceiptPreview html={html} />}
      onSave={() => submitForm()}
      onUnpublish={() => submitForm({ unpublish: true })}
      isProcessing={form.processing}
      onBeforeNavigate={saveBeforeNavigate}
    >
      <form>
        <section className="grid gap-8 p-4! md:p-8!">
          <Fieldset>
            <Switch
              checked={form.data.combined_receipt_enabled}
              onChange={(evt) => form.setData("combined_receipt_enabled", evt.target.checked)}
              aria-describedby={descriptionId}
              label="Show the bundle as one item on the receipt"
            />
            <FieldsetDescription id={descriptionId}>
              Buyers get one message and one button for the whole bundle, instead of the ones set on each product.
            </FieldsetDescription>
          </Fieldset>
          {form.data.combined_receipt_enabled ? (
            <>
              <CustomViewContentButtonTextInput
                value={form.data.custom_view_content_button_text}
                onChange={(value) => form.setData("custom_view_content_button_text", value)}
                maxLength={props.custom_view_content_button_text_max_length}
              />
              <CustomReceiptTextInput
                value={form.data.custom_receipt_text}
                onChange={(value) => form.setData("custom_receipt_text", value)}
                maxLength={props.custom_receipt_text_max_length}
              />
            </>
          ) : null}
        </section>
      </form>
    </BundleEditLayout>
  );
}
