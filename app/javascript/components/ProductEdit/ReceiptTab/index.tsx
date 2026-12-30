import * as React from "react";

import { Layout } from "$app/components/ProductEdit/Layout";
import { ReceiptPreview, useReceiptPreview } from "$app/components/ProductEdit/ReceiptPreview";
import { CustomFailedPaymentTextInput } from "$app/components/ProductEdit/ReceiptTab/CustomFailedPaymentTextInput";
import { CustomReceiptTextInput } from "$app/components/ProductEdit/ReceiptTab/CustomReceiptTextInput";
import { CustomViewContentButtonTextInput } from "$app/components/ProductEdit/ReceiptTab/CustomViewContentButtonTextInput";
import { ReceiptUpsellInput } from "$app/components/ProductEdit/ReceiptTab/ReceiptUpsellInput";
import { useProductEditContext } from "$app/components/ProductEdit/state";

export const ReceiptTab = () => {
  const { product, updateProduct } = useProductEditContext();
  const { subject, html } = useReceiptPreview();

  return (
    <Layout
      preview={<ReceiptPreview html={html} />}
      receiptSubject={subject}
      previewScaleFactor={1}
      showBorder={false}
      showNavigationButton={false}
    >
      <div className="squished">
        <form>
          <section className="grid gap-8 p-4! md:p-8! mobile-app:gap-4">
            <CustomViewContentButtonTextInput
              value={product.custom_view_content_button_text}
              onChange={(value) => updateProduct({ custom_view_content_button_text: value })}
              maxLength={product.custom_view_content_button_text_max_length}
            />
            <CustomReceiptTextInput
              value={product.custom_receipt_text}
              onChange={(value) => updateProduct({ custom_receipt_text: value })}
              maxLength={product.custom_receipt_text_max_length}
            />
            <ReceiptUpsellInput
              value={product.receipt_upsell}
              onChange={(changes) =>
                updateProduct({
                  ...("receipt_upsell_product_id" in changes
                    ? {
                        receipt_upsell_product_id: changes.receipt_upsell_product_id ?? null,
                        receipt_upsell: {
                          ...product.receipt_upsell,
                          product_id: changes.receipt_upsell_product_id ?? null,
                        },
                      }
                    : {}),
                  ...("receipt_upsell_text" in changes
                    ? {
                        receipt_upsell_text: changes.receipt_upsell_text ?? null,
                        receipt_upsell: { ...product.receipt_upsell, text: changes.receipt_upsell_text ?? null },
                      }
                    : {}),
                })
              }
            />
            <CustomFailedPaymentTextInput
              value={product.custom_failed_payment_text}
              onChange={(value) => updateProduct({ custom_failed_payment_text: value })}
              maxLength={product.custom_failed_payment_text_max_length}
            />
          </section>
        </form>
      </div>
    </Layout>
  );
};
