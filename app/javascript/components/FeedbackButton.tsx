import * as React from "react";

import { ContactSupportModal } from "$app/components/Support/ContactSupportModal";

export const FeedbackButton = ({
  className,
  children = "Feedback",
}: {
  className?: string;
  children?: React.ReactNode;
}) => {
  const [open, setOpen] = React.useState(false);
  return (
    <>
      <button type="button" className={className} aria-haspopup="dialog" onClick={() => setOpen(true)}>
        {children}
      </button>
      <ContactSupportModal feedback open={open} onClose={() => setOpen(false)} />
    </>
  );
};
