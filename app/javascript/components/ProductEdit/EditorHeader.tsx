import * as React from "react";

export const EditorHeader = ({
  title,
  sections,
  sectionPicker,
  actions,
  versionPicker,
  headerRef,
}: {
  title: string;
  sections: React.ReactNode;
  sectionPicker: React.ReactNode;
  actions: React.ReactNode;
  versionPicker?: React.ReactNode;
  headerRef?: React.Ref<HTMLDivElement>;
}) => (
  <>
    {title ? (
      <h1 className="px-4 pt-3 pb-2 text-lg md:sr-only mobile-app:pt-4 mobile-app:pb-0">
        <span className="line-clamp-2 wrap-anywhere">{title}</span>
      </h1>
    ) : null}
    <div
      ref={headerRef}
      role="region"
      tabIndex={-1}
      aria-label="Product editor controls"
      className="@container sticky top-0 z-10 grid grid-cols-[minmax(0,1fr)_auto] items-center gap-2 border-b border-border bg-body px-4 py-2 md:grid-cols-[minmax(0,1fr)_auto_minmax(max-content,1fr)] md:gap-4 md:px-8 dark:border-foreground/50 mobile-app:gap-y-4 mobile-app:py-4"
    >
      <span aria-hidden="true" className="hidden truncate text-base font-bold md:block" title={title}>
        {title}
      </span>
      <div className="hidden md:block">{sections}</div>
      <div className="min-w-0 md:hidden">{sectionPicker}</div>
      <div className="flex items-center justify-end gap-2">{actions}</div>
      {versionPicker ? <div className="col-span-full max-w-sm">{versionPicker}</div> : null}
    </div>
  </>
);
