import * as React from "react";

import { request, assertResponseError } from "$app/utils/request";

import { useProductEditContext } from "$app/components/ProductEdit/state";

const PREVIEW_DEBOUNCE_MS = 300;

// The receipt preview endpoint renders the REAL mailer template server-side and returns the
// subject alongside the body HTML. Both come from the same Rails response so the email-style
// chrome (Subject line) can never disagree with the rendered receipt below it — computing the
// subject client-side from unsaved form state while the body reflected saved server state let
// the two drift apart.
export const useReceiptPreview = () => {
  const {
    uniquePermalink,
    product: { custom_receipt_text, custom_view_content_button_text },
  } = useProductEditContext();
  return useReceiptPreviewRequest({ uniquePermalink, custom_receipt_text, custom_view_content_button_text });
};

export const useReceiptPreviewRequest = ({
  uniquePermalink,
  custom_receipt_text,
  custom_view_content_button_text,
  combined_receipt_enabled,
}: {
  uniquePermalink: string;
  custom_receipt_text: string | null;
  custom_view_content_button_text: string | null;
  combined_receipt_enabled?: boolean;
}) => {
  const [preview, setPreview] = React.useState<{ subject: string | null; html: string }>({
    subject: null,
    html: "",
  });

  const hasRequestedPreview = React.useRef(false);
  React.useEffect(() => {
    let active = true;
    const fetchReceiptPreview = async () => {
      try {
        const url = Routes.internal_product_receipt_preview_path(uniquePermalink, {
          params: {
            custom_receipt_text,
            custom_view_content_button_text,
            ...(combined_receipt_enabled === undefined ? {} : { combined_receipt_enabled }),
          },
        });

        const response = await request({
          method: "GET",
          url,
          accept: "json",
        });

        const data: unknown = await response.json();
        if (!active) return;
        if (
          response.ok &&
          typeof data === "object" &&
          data !== null &&
          "subject" in data &&
          typeof data.subject === "string" &&
          "html" in data &&
          typeof data.html === "string"
        ) {
          setPreview({ subject: data.subject, html: data.html });
        } else {
          setPreview({ subject: null, html: "Error loading receipt preview" });
        }
      } catch (error) {
        if (!active) return;
        assertResponseError(error);
        setPreview({ subject: null, html: "Error loading receipt preview" });
      }
    };
    const timeout = hasRequestedPreview.current
      ? setTimeout(() => void fetchReceiptPreview(), PREVIEW_DEBOUNCE_MS)
      : null;
    if (!hasRequestedPreview.current) {
      hasRequestedPreview.current = true;
      void fetchReceiptPreview();
    }
    return () => {
      // Invalidate immediately when inputs change, including the debounce window.
      active = false;
      if (timeout !== null) clearTimeout(timeout);
    };
  }, [uniquePermalink, custom_receipt_text, custom_view_content_button_text, combined_receipt_enabled]);

  return preview;
};

// The endpoint returns a whole email document, and Premailer keeps any rule it cannot inline in a
// <style> tag (`preserve_reset` defaults to true, and its reset selectors match `body`). Rendered
// inline, the email's `body` rule (color, font-family) applies to the product editor around it and
// restyles the editor's title, tabs and labels. An iframe gives the email its own document, the way
// a mail client does, so those rules cannot reach the page. Same approach as the cart recovery
// preview in ShareTab/CartRecoveryCard.
export const ReceiptPreview = ({ html }: { html: string }) => {
  const [height, setHeight] = React.useState(0);
  const observer = React.useRef<ResizeObserver | null>(null);
  React.useEffect(() => () => observer.current?.disconnect(), []);

  return (
    <iframe
      title="Receipt preview"
      // Sandboxed without allow-scripts, forms, popups or top navigation: the receipt is inert HTML.
      sandbox="allow-same-origin"
      srcDoc={html}
      className="block w-full border-0"
      style={{ height }}
      onLoad={(event) => {
        observer.current?.disconnect();
        const body = event.currentTarget.contentDocument?.body;
        if (!body) return;
        observer.current = new ResizeObserver(() => setHeight(body.scrollHeight));
        observer.current.observe(body);
      }}
    />
  );
};
