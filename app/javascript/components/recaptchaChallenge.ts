import * as React from "react";

// Whether Google shows its picture test now. It is one per page, whichever form asked for it.
let isOpen = false;
const listeners = new Set<() => void>();
export const setRecaptchaChallengeOpen = (open: boolean) => {
  isOpen = open;
  listeners.forEach((listener) => listener());
};

export const useIsRecaptchaChallengeOpen = () =>
  React.useSyncExternalStore(
    (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    () => isOpen,
    () => false,
  );
