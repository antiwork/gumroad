import * as React from "react";

// Scroll positions can land a fraction of a pixel short of an edge (zoom, device pixel ratio).
const SCROLL_EDGE_TOLERANCE_PX = 1;

// Which sides of a horizontally scrolling row still have content past them.
export const useOverflowEdges = () => {
  const listRef = React.useRef<HTMLDivElement>(null);
  const [edges, setEdges] = React.useState({ start: false, end: false });

  React.useEffect(() => {
    const list = listRef.current;
    if (!list) return;
    const update = () => {
      const start = list.scrollLeft > SCROLL_EDGE_TOLERANCE_PX;
      const end = list.scrollLeft < list.scrollWidth - list.clientWidth - SCROLL_EDGE_TOLERANCE_PX;
      setEdges((edges) => (edges.start === start && edges.end === end ? edges : { start, end }));
    };
    update();
    if ("fonts" in document) void document.fonts.ready.then(update);
    list.addEventListener("scroll", update, { passive: true });
    const resizeObserver = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(update);
    resizeObserver?.observe(list);
    // Items that are added, renamed or removed change the content's width without resizing the row.
    const mutationObserver = new MutationObserver(update);
    mutationObserver.observe(list, { childList: true, subtree: true, characterData: true });
    return () => {
      list.removeEventListener("scroll", update);
      resizeObserver?.disconnect();
      mutationObserver.disconnect();
    };
  }, []);

  return { listRef, edges };
};
