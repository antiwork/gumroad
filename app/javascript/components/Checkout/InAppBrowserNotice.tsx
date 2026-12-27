import ClipboardJS from "clipboard";
import * as React from "react";

import { IN_APP_BROWSER_NOTICE } from "$app/utils/inAppBrowser";

import { Button } from "$app/components/Button";
import { Alert } from "$app/components/ui/Alert";

const COPIED_RESET_MS = 2000;

// ClipboardJS.copy returns the text whether or not the browser copied it, so its return value says
// nothing. A working execCommand("copy") fires a `copy` event on the document while it runs; that
// event is the only signal of success.
const copyWithExecCommand = (text: string) => {
  let copied = false;
  const onCopy = () => (copied = true);
  document.addEventListener("copy", onCopy);
  try {
    ClipboardJS.copy(text);
  } catch {
    copied = false;
  } finally {
    document.removeEventListener("copy", onCopy);
  }
  return copied;
};

// Many in-app webviews (Instagram, TikTok) have no navigator.clipboard, or have one that rejects.
// A missing navigator.clipboard throws a TypeError here before the first await, so the catch runs
// in the same tick as the tap and the fallback still has the user gesture it needs.
const copyText = async (text: string) => {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    return copyWithExecCommand(text);
  }
};

// `url` carries the cart into the browser the buyer pastes it in. The address bar cannot: the
// checkout strips its query string after the first render, so it is a bare /checkout by then.
export const InAppBrowserNotice = ({ url = null }: { url?: string | null }) => {
  const [status, setStatus] = React.useState<"initial" | "copied" | "failed">("initial");
  const resetTimeout = React.useRef<ReturnType<typeof setTimeout> | null>(null);

  React.useEffect(
    () => () => {
      if (resetTimeout.current) clearTimeout(resetTimeout.current);
    },
    [],
  );

  const copyLink = async () => {
    if (resetTimeout.current) clearTimeout(resetTimeout.current);
    if (await copyText(url ?? window.location.href)) {
      setStatus("copied");
      resetTimeout.current = setTimeout(() => setStatus("initial"), COPIED_RESET_MS);
    } else {
      setStatus("failed");
    }
  };

  return (
    <>
      <Alert variant="warning">
        <div className="@container">
          <div className="flex flex-col items-start gap-3 @sm:flex-row @sm:items-center @sm:justify-between">
            <div className="grid gap-1">
              <p>{IN_APP_BROWSER_NOTICE}</p>
              {status === "failed" ? <p className="text-sm">Couldn't copy. Use the app's menu instead.</p> : null}
            </div>
            {/* min-w keeps the button from changing width when the label changes. */}
            <Button size="sm" className="min-w-24 shrink-0" onClick={() => void copyLink()}>
              {status === "copied" ? "Copied" : "Copy link"}
            </Button>
          </div>
        </div>
      </Alert>
      {/* Outside the Alert: it is role="alert", and a change inside it would make a screen reader
          read the whole notice again. A new accessible name on a button is not announced at all. */}
      <span role="status" aria-live="polite" className="sr-only">
        {status === "copied" ? "Link copied" : status === "failed" ? "Couldn't copy. Use the app's menu instead." : ""}
      </span>
    </>
  );
};
