import * as React from "react";

/** One thing of a membership in two lines, with what changes it at the end. */
export const ManageRow = ({
  title,
  detail,
  children,
}: {
  title: React.ReactNode;
  detail: React.ReactNode;
  children: React.ReactNode;
}) => (
  <div
    data-slot="manage-row"
    className="flex min-h-11 items-center justify-between gap-[var(--gridColumnSpacing,1rem)]"
  >
    <div className="grid gap-0.5 leading-snug">
      <span>{title}</span>
      {detail ? <span className="text-sm text-muted">{detail}</span> : null}
    </div>
    {children}
  </div>
);
