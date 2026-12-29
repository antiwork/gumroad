import * as React from "react";

// React renders the observer's update after the browser has painted the element in its new size once. To have the new
// size before that paint, pass the value that resizes the element as `resizesWith`.
export const useElementDimensions = (ref: React.RefObject<HTMLElement>, resizesWith?: unknown) => {
  const [dimensions, setDimensions] = React.useState<DOMRect | null>(null);
  const updateDimensions = () => {
    const el = ref.current;
    if (!el) return;
    const { x, y } = el.getBoundingClientRect();
    setDimensions(new DOMRect(x, y, el.clientWidth, el.clientHeight));
  };
  React.useLayoutEffect(() => {
    if (resizesWith !== undefined) updateDimensions();
  }, [resizesWith]);
  React.useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const observer = new ResizeObserver(updateDimensions);
    observer.observe(el);
    updateDimensions();
    return () => observer.disconnect();
  }, [ref.current]);
  return dimensions;
};
