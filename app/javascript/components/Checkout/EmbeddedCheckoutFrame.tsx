import { Head } from "@inertiajs/react";
import * as React from "react";

import { type Result } from "$app/components/Checkout/cartState";
import { useIsRecaptchaChallengeOpen } from "$app/components/recaptchaChallenge";
import { useElementDimensions } from "$app/components/useElementDimensions";
import { useRunOnce } from "$app/components/useRunOnce";

// Any site can frame a checkout, so a message holds nothing about the buyer.
const tellParent = (message: Record<string, unknown>) => window.parent.postMessage(message, "*");

// The seller looks each `id` up with `GET /v2/sales/:id`: a message alone proves no payment.
export const tellParentOfPurchase = (results: Result[]) => {
  const sales = results.flatMap(({ result }) =>
    result.success ? [{ id: result.id, permalink: result.permalink, quantity: result.quantity }] : [],
  );
  if (sales.length > 0) tellParent({ type: "purchase", sales });
};

/** A frame scrolls by itself, or is as tall as the checkout: then the page around it has to scroll. */
export const scrollToTopOfFrame = () => {
  window.scrollTo(0, 0);
  tellParent({ type: "scroll-into-view", top: 0, bottom: 0 });
};

/** The seller's app reads the new state from its own server. It can open an expired page again, but not an ended one. */
export const tellParentOfMembership = (type: "updated" | "confirmation_sent" | "cancelled" | "expired" | "ended") =>
  tellParent({ type });

const LoadingPartsContext = React.createContext<React.Dispatch<React.SetStateAction<number>> | null>(null);

export const useIsFramed = () => React.useContext(LoadingPartsContext) !== null;

// For a part of the checkout that takes time to load: a frame is not `ready` before it is there.
export const useHoldsBackReady = (loading: boolean) => {
  const setLoadingParts = React.useContext(LoadingPartsContext);
  // A layout effect, so the frame counts the part before it asks for the first time.
  React.useLayoutEffect(() => {
    if (!loading || !setLoadingParts) return;
    setLoadingParts((parts) => parts + 1);
    return () => setLoadingParts((parts) => parts - 1);
  }, [loading, setLoadingParts]);
};

// How long the height has to stay the same before the form counts as complete.
const SETTLED_AFTER_MS = 150;

// Google's picture test is up to 580 pixels tall. It opens over the form, and a shorter frame cuts it off.
const RECAPTCHA_CHALLENGE_HEIGHT = 600;

export const EmbeddedCheckoutFrame = ({ children }: { children: React.ReactNode }) => {
  const ref = React.useRef<HTMLDivElement>(null);
  const height = useElementDimensions(ref)?.height;
  const isChallengeOpen = useIsRecaptchaChallengeOpen();
  const [loadingParts, setLoadingParts] = React.useState(0);
  const [ready, setReady] = React.useState(false);

  useRunOnce(() => tellParent({ type: "loaded" }));
  React.useEffect(() => {
    if (height === undefined) return;
    tellParent({ type: "height", height: isChallengeOpen ? Math.max(height, RECAPTCHA_CHALLENGE_HEIGHT) : height });
  }, [height, isChallengeOpen]);
  React.useEffect(() => {
    if (loadingParts > 0) return;
    const timer = setTimeout(() => setReady(true), SETTLED_AFTER_MS);
    return () => clearTimeout(timer);
  }, [loadingParts, height]);
  // The whole form is there in its last size, so the page around can show it in one step.
  React.useEffect(() => {
    if (!ready || !ref.current) return;
    // Chrome can stop painting the frame while Stripe loads. The observer is then late with the last height.
    const lastHeight = ref.current.clientHeight;
    if (lastHeight !== height) tellParent({ type: "height", height: lastHeight });
    tellParent({ type: "ready" });
  }, [ready]);

  return (
    // flow-root keeps the margins of what is inside in the height that we report.
    <div ref={ref} className="flow-root">
      {/* A link that opened in the frame would replace the checkout, with no way back. */}
      <Head>
        <base target="_blank" />
      </Head>
      <LoadingPartsContext.Provider value={setLoadingParts}>{children}</LoadingPartsContext.Provider>
    </div>
  );
};
