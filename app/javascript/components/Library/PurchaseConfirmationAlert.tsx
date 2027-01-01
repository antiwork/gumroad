import { X } from "@boxicons/react";
import * as React from "react";

import { Alert } from "$app/components/ui/Alert";

export const PurchaseConfirmationAlert = ({ message, onClose }: { message: string | null; onClose: () => void }) => {
  const ref = React.useRef<HTMLDivElement>(null);

  // A buyer who paid at the end of the checkout form is still scrolled down when the Library replaces it.
  React.useEffect(() => {
    if (message) ref.current?.scrollIntoView({ block: "center" });
  }, [message]);

  // The live region is on the page before its message, because screen readers skip one that arrives already filled.
  return (
    <div ref={ref} role="status" className="mb-0">
      {message ? (
        <Alert role="presentation" variant="success" className="mb-5">
          <div className="flex items-start gap-2">
            <div className="flex-1 wrap-anywhere">{message}</div>
            <button
              type="button"
              className="relative flex size-[1lh] shrink-0 cursor-pointer items-center justify-center text-muted all-unset before:absolute before:-inset-2 before:content-[''] hover:text-primary focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-current"
              aria-label="Close"
              onClick={onClose}
            >
              <X className="size-4" />
            </button>
          </div>
        </Alert>
      ) : null}
    </div>
  );
};
