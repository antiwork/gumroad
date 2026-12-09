import * as React from "react";

import { Tabs } from "$app/components/ui/Tabs";
import { useOverflowEdges } from "$app/components/useOverflowEdges";

const EDGE_FADE = "2.5rem";

const edgeMask = ({ start, end }: { start: boolean; end: boolean }) => {
  if (start && end)
    return `linear-gradient(to right, transparent, black ${EDGE_FADE}, black calc(100% - ${EDGE_FADE}), transparent)`;
  if (start) return `linear-gradient(to right, transparent, black ${EDGE_FADE})`;
  if (end) return `linear-gradient(to left, transparent, black ${EDGE_FADE})`;
  return undefined;
};

// Below the wide breakpoint the row scrolls out to the screen's edges and fades on each side that has
// tabs past it, so a cut tab reads as "more". The negative margin cancels the profile header's side
// padding, and max-w-none lifts the global max-width cap that would undo it.
export const ProfileTabs = ({ children }: { children: React.ReactNode }) => {
  const { listRef, edges } = useOverflowEdges();
  const mask = edgeMask(edges);
  return (
    <Tabs
      ref={listRef}
      aria-label="Profile Tabs"
      className="-mx-4 max-w-none px-4 lg:mx-0 lg:flex-wrap lg:px-0"
      style={{ maskImage: mask, WebkitMaskImage: mask }}
    >
      {children}
    </Tabs>
  );
};
