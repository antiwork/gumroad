/// <reference lib="es2022.intl" />

export type PrintLimit = "current_page" | "none";

// Cuts a selection after `limit` words. Intl.Segmenter counts words in scripts written
// without spaces (Chinese, Japanese, Thai) too, where splitting on spaces would count one.
export const truncateToWords = (text: string, limit: number): string => {
  let words = 0;
  for (const { segment, index, isWordLike } of new Intl.Segmenter(undefined, { granularity: "word" }).segment(text)) {
    if (!isWordLike) continue;
    words += 1;
    if (words > limit) return text.slice(0, index).trimEnd();
    if (words === limit) return text.slice(0, index + segment.length);
  }
  return text;
};

// These deter casual copying only: the page still holds the whole document.
export const limitCopying = (limit: number): (() => void) => {
  // Capture phase on window, so this runs before pdf.js's own copy handlers and replaces them.
  const onCopy = (event: ClipboardEvent) => {
    event.preventDefault();
    event.stopImmediatePropagation();
    event.clipboardData?.setData("text/plain", truncateToWords(window.getSelection()?.toString() ?? "", limit));
  };
  // Dragging selected text into another window would carry all of it.
  const onDragStart = (event: DragEvent) => event.preventDefault();
  window.addEventListener("copy", onCopy, true);
  window.addEventListener("dragstart", onDragStart, true);
  return () => {
    window.removeEventListener("copy", onCopy, true);
    window.removeEventListener("dragstart", onDragStart, true);
  };
};

export const printLimitCss = (limit: PrintLimit, pageNumber: number): string => {
  if (limit === "none") return "body { display: none !important; }";
  const page = `.pdfViewer .page[data-page-number="${pageNumber}"]`;
  return [
    "body * { visibility: hidden !important; }",
    // The other pages keep their space, and the padding stands in for the page lifted out of the flow.
    // A shorter document would move the scroll position and lose the buyer's saved page.
    ".pdfViewer { padding-bottom: 10000px !important; overflow-anchor: none; }",
    `${page}, ${page} * { visibility: visible !important; }`,
    `${page} { position: fixed !important; top: 0; left: 0; margin: 0 !important; }`,
  ].join("\n");
};
