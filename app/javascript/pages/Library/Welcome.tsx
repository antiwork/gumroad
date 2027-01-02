import { Link, router, usePage, usePoll } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";

import { SCENE_DURATION_MS, WelcomeProduct, WelcomeScene } from "$app/components/Library/WelcomeScene";

type Props = { products: WelcomeProduct[]; ready: boolean };

const POLL_INTERVAL_MS = 1_000;
// What is still missing then joins the library while the buyer is already in it.
const TIME_LIMIT_MS = 10_000;
// With reduced motion nothing moves: the finished scene only needs to be read.
const REDUCED_MOTION_DURATION_MS = 1_500;
const OPEN_LIBRARY = {
  replace: true,
  // The scene fades into the library. The browser skips that in a tab nobody looks at, which is no error.
  viewTransition: ({ ready }: ViewTransition) => void ready.catch(() => null),
};

const prefersReducedMotion = () =>
  typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

const useElapsed = (duration: number) => {
  const [elapsed, setElapsed] = React.useState(false);
  React.useEffect(() => {
    const timeout = setTimeout(() => setElapsed(true), duration);
    return () => clearTimeout(timeout);
  }, [duration]);
  return elapsed;
};

function LibraryWelcomePage() {
  const { products, ready } = cast<Props>(usePage().props);
  const [sceneDuration] = React.useState(() =>
    prefersReducedMotion() ? REDUCED_MOTION_DURATION_MS : SCENE_DURATION_MS,
  );
  const sceneEnded = useElapsed(sceneDuration);
  const timeLimitReached = useElapsed(TIME_LIMIT_MS);
  const libraryOpens = (ready && sceneEnded) || timeLimitReached;
  const readyPoll = usePoll(POLL_INTERVAL_MS, { only: ["ready"] }, { autoStart: !ready });

  React.useEffect(() => {
    if (!ready) return;
    readyPoll.stop();
    // The library loads behind the scene, so that it opens at once.
    if (!sceneEnded) router.prefetch(Routes.library_path());
  }, [ready]);

  React.useEffect(() => {
    if (libraryOpens) router.visit(Routes.library_path(), OPEN_LIBRARY);
  }, [libraryOpens]);

  return (
    <main className="flex min-h-dvh flex-col items-center justify-center overflow-hidden bg-pink text-center dark:bg-violet">
      <WelcomeScene products={products} />
      <div className="relative grid gap-3 p-4">
        <div role="status" className="grid gap-1">
          <h1 className="text-2xl">Your account is confirmed</h1>
          <p>We're putting your library together.</p>
        </div>
        <Link href={Routes.library_path()} {...OPEN_LIBRARY} className="underline">
          Go to library
        </Link>
      </div>
    </main>
  );
}

LibraryWelcomePage.loggedInUserLayout = true;

export default LibraryWelcomePage;
