import { X } from "@boxicons/react";
import * as Dialog from "@radix-ui/react-dialog";
import * as React from "react";

import { classNames } from "$app/utils/classNames";

export const Sheet = ({
  children,
  className,
  modal = false,
  ...props
}: { className?: string; modal?: boolean } & React.ComponentProps<typeof Dialog.Root>) => (
  <Dialog.Root {...props} modal={modal}>
    <Dialog.Portal>
      {modal ? <Dialog.Overlay className="fixed inset-0 z-40 bg-black/80" /> : null}
      <Dialog.Content
        className={classNames(
          "fixed inset-0 z-40 flex flex-col gap-4 overflow-auto border-border bg-background p-6 md:left-[unset] md:w-[40vw] md:border-l",
          className,
        )}
        aria-modal
        onPointerDownOutside={(e) => {
          if (!modal) e.preventDefault();
        }}
        onFocusOutside={(e) => {
          if (!modal) e.preventDefault();
        }}
      >
        {children}
      </Dialog.Content>
    </Dialog.Portal>
  </Dialog.Root>
);
export const SheetHeader = ({ children }: { children: React.ReactNode }) => (
  <div className="flex items-start gap-4">
    <Dialog.Title className="grow">{children}</Dialog.Title>
    <Dialog.Close className="-m-3 shrink-0 cursor-pointer p-3 all-unset" aria-label="Close">
      <X className="size-5" />
    </Dialog.Close>
  </div>
);
