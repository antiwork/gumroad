import { X } from "@boxicons/react";
import * as Dialog from "@radix-ui/react-dialog";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

export const Modal = ({
  className,
  title,
  children,
  footer,
  allowClose = true,
  onClose,
  modal = true,
  usePortal = true,
  onCloseAutoFocus,
  ...props
}: {
  className?: string;
  title?: string;
  children: React.ReactNode;
  footer?: React.ReactNode;
  allowClose?: boolean;
  usePortal?: boolean;
  onClose?: () => void;
  onCloseAutoFocus?: (event: Event) => void;
} & Omit<React.ComponentProps<typeof Dialog.Root>, "onOpenChange">) => {
  const content = (
    <>
      <Dialog.Content
        aria-modal={modal}
        // Centred with margins, not `translate`: browsers without that property left the dialog half off-screen.
        className={classNames(
          "fixed inset-0 z-51 m-auto flex h-fit max-h-[90%] w-fit max-w-[min(43.75rem,100%-2rem)] min-w-[min(20rem,100%-2rem)] flex-col gap-4 overflow-y-auto rounded border border-border bg-background p-8 shadow-lg max-sm:p-4 dark:shadow-none mobile-app:rounded-3xl mobile-app:border-transparent mobile-app:shadow-xl",
          className,
        )}
        onOpenAutoFocus={(e) => {
          if (!modal) e.preventDefault();
        }}
        onCloseAutoFocus={onCloseAutoFocus}
        onEscapeKeyDown={(event) => {
          if (!allowClose) event.preventDefault();
        }}
        onInteractOutside={(event) => {
          if (!allowClose) event.preventDefault();
        }}
      >
        {title ? (
          <div className="flex items-start justify-between gap-4">
            <Dialog.Title data-slot="dialog-title">{title}</Dialog.Title>
            {allowClose ? (
              <Dialog.Close className="-m-3 shrink-0 cursor-pointer p-3 text-base all-unset" aria-label="Close">
                <X className="size-5" />
              </Dialog.Close>
            ) : null}
          </div>
        ) : null}
        {children}
        {footer ? <footer className="grid gap-4 sm:flex sm:justify-end">{footer}</footer> : null}
      </Dialog.Content>
      <Dialog.Overlay className="fixed inset-0 z-50 bg-backdrop" />
    </>
  );

  return (
    <Dialog.Root
      onOpenChange={(open) => {
        if (!open && allowClose) onClose?.();
      }}
      modal={modal}
      {...props}
    >
      {usePortal ? <Dialog.Portal>{content}</Dialog.Portal> : content}
    </Dialog.Root>
  );
};
