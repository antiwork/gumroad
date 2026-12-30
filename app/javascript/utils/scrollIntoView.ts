/** Safari doesn't scroll a host page from a cross-origin frame, so the widget scripts do it. */
export const scrollIntoView = (element: Element, options: boolean | ScrollIntoViewOptions) => {
  element.scrollIntoView(options);
  if (window.parent === window) return;
  // A field comes with its label.
  const { top, bottom } = (element.closest("fieldset") ?? element).getBoundingClientRect();
  window.parent.postMessage({ type: "scroll-into-view", top, bottom }, "*");
};
