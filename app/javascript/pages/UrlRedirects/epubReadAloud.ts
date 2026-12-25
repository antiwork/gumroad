import type { Book, Contents, Location as EpubLocation, Rendition } from "epubjs";

import { displayEpubLocation } from "$app/pages/UrlRedirects/epub";
import { cast } from "$app/utils/cast";

import type { ReactNativeMessage } from "$app/components/useReactNativeMessage";

// The native app speaks the book, because Android web views have no speech synthesis. This module
// gives it the text of a section and keeps the visible page on the word that is being spoken.

type TextRun = { start: number; length: number; node: Text; nodeOffset: number };
export type EpubTextBlock = { text: string; runs: TextRun[] };

const skippedElements = new Set([
  "audio",
  "canvas",
  "head",
  "iframe",
  "noscript",
  "object",
  "rp",
  "rt",
  "script",
  "style",
  "svg",
  "template",
  "video",
]);

const blockElements = new Set([
  "address",
  "article",
  "aside",
  "blockquote",
  "body",
  "caption",
  "center",
  "dd",
  "details",
  "div",
  "dl",
  "dt",
  "figcaption",
  "figure",
  "footer",
  "form",
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "header",
  "hr",
  "li",
  "main",
  "nav",
  "ol",
  "p",
  "pre",
  "section",
  "summary",
  "table",
  "tbody",
  "td",
  "tfoot",
  "th",
  "thead",
  "tr",
  "ul",
]);

const isSpoken = (element: Element) =>
  !skippedElements.has(element.localName) &&
  !element.hasAttribute("hidden") &&
  element.getAttribute("aria-hidden") !== "true" &&
  element.getAttribute("role") !== "doc-pagebreak" &&
  !(element.getAttribute("epub:type") ?? "").split(/\s+/u).includes("pagebreak");

// Splits a section into paragraphs, headings and list items. Every run maps a stretch of the
// cleaned text back to its text node, so a spoken word can be found on the page. The text sent to
// the app and the rendered page come from separate copies of the section, and both go through here.
export const collectEpubTextBlocks = (root: Element): EpubTextBlock[] => {
  const blocks: EpubTextBlock[] = [];
  let block: EpubTextBlock = { text: "", runs: [] };
  let needsSpace = false;

  const endBlock = () => {
    if (block.text) blocks.push(block);
    block = { text: "", runs: [] };
    needsSpace = false;
  };
  const addText = (node: Text) => {
    for (const match of node.data.matchAll(/[\s\u00ad]+|[^\s\u00ad]+/gu)) {
      if (/^[\s\u00ad]/u.test(match[0])) {
        if (/\s/u.test(match[0])) needsSpace = true;
        continue;
      }
      if (needsSpace && block.text) block.text += " ";
      needsSpace = false;
      block.runs.push({ start: block.text.length, length: match[0].length, node, nodeOffset: match.index });
      block.text += match[0];
    }
  };
  const visit = (element: Element) => {
    if (!isSpoken(element)) return;
    if (element.localName === "br") {
      endBlock();
      return;
    }
    const isBlock = blockElements.has(element.localName);
    if (isBlock) endBlock();
    for (const child of element.childNodes) {
      // Nodes in the reader's iframe belong to another realm, so instanceof does not work on them.
      if (child.nodeType === Node.ELEMENT_NODE) visit(cast<Element>(child));
      else if (child.nodeType === Node.TEXT_NODE || child.nodeType === Node.CDATA_SECTION_NODE)
        addText(cast<Text>(child));
    }
    if (isBlock) endBlock();
  };

  visit(root);
  endBlock();
  return blocks;
};

export const findEpubTextRange = (block: EpubTextBlock, offset: number) => {
  const run = block.runs.find(({ start, length }) => offset < start + length);
  if (!run) return null;
  const nodeOffset = run.nodeOffset + Math.max(0, offset - run.start);
  const range = run.node.ownerDocument.createRange();
  range.setStart(run.node, nodeOffset);
  range.setEnd(run.node, nodeOffset + 1);
  return range;
};

export const findEpubTextPosition = (blocks: EpubTextBlock[], range: Range) => {
  const start = range.cloneRange();
  start.collapse(true);
  for (const [index, { runs }] of blocks.entries()) {
    for (const run of runs) {
      if (start.comparePoint(run.node, run.nodeOffset + run.length) <= 0) continue;
      const skipped = run.node === start.startContainer ? Math.max(0, start.startOffset - run.nodeOffset) : 0;
      return { index, offset: run.start + skipped };
    }
  }
  return null;
};

const findBody = (contentDocument: Document) =>
  contentDocument.getElementsByTagName("body")[0] ?? contentDocument.documentElement;

const findLanguage = (contentDocument: Document) => {
  for (const element of [findBody(contentDocument), contentDocument.documentElement]) {
    const language = element.getAttribute("lang") || element.getAttribute("xml:lang");
    if (language) return language;
  }
  return null;
};

const postToMobileApp = (message: object) => window.ReactNativeWebView?.postMessage(JSON.stringify(message));

type EpubReaderMessage = Extract<ReactNativeMessage, { type: `mobileAppEpub${string}` }>;
type Position = { section: number; block: number; offset: number };

export const createEpubReadAloud = ({
  book,
  rendition,
  container,
  sectionIndexes,
}: {
  book: Book;
  rendition: Rendition;
  container: HTMLElement;
  sectionIndexes: number[];
}) => {
  let visible: EpubLocation | null = null;
  // The place before the reader's own page turn, until epub.js reports where it went.
  let readerLeft: { cfi: string | null } | null = null;
  let isFollowing = false;
  let isDisplaying = false;
  let pendingPosition: Position | null = null;
  let collected: { document: Document; blocks: EpubTextBlock[] } | null = null;

  const findRenderedSection = (spineIndex: number) => {
    // epub.js types this as one object, but it returns a list with one entry per rendered section.
    const contents = cast<Contents[]>(rendition.getContents()).find(({ sectionIndex }) => sectionIndex === spineIndex);
    if (!contents) return null;
    if (collected?.document !== contents.document)
      collected = { document: contents.document, blocks: collectEpubTextBlocks(findBody(contents.document)) };
    return { contents, blocks: collected.blocks };
  };

  const findVisibleStart = (spineIndex: number) => {
    const section = findRenderedSection(spineIndex);
    if (!section || visible?.start.index !== spineIndex) return null;
    // A section that starts on this page is read from its first word, even when an image comes first.
    if (visible.start.displayed.page <= 1) return null;
    const range = cast<Range | null | undefined>(rendition.getRange(visible.start.cfi));
    return range ? findEpubTextPosition(section.blocks, range) : null;
  };

  const sendText = async ({
    requestId,
    section,
    fromVisible,
  }: {
    requestId: string;
    section: number;
    fromVisible: boolean;
  }) => {
    try {
      const spineIndex = sectionIndexes[section - 1];
      if (spineIndex === undefined) throw new Error("Unknown EPUB section");
      // Reads the archive directly. epub.js renders on animation frames, which stop in the background.
      const contentDocument = cast<Document>(await book.load(book.spine.get(spineIndex).url));
      const start = fromVisible ? findVisibleStart(spineIndex) : null;
      const blocks = collectEpubTextBlocks(findBody(contentDocument)).flatMap(({ text }, index) => {
        if (start && index < start.index) return [];
        const offset = start?.index === index ? start.offset : 0;
        return [{ index, offset, text: text.slice(offset) }];
      });
      isFollowing = true;
      postToMobileApp({
        type: "epubText",
        payload: {
          requestId,
          section,
          blocks,
          language:
            findLanguage(contentDocument) ?? (cast<string | undefined>(book.packaging.metadata.language) || null),
        },
      });
    } catch {
      postToMobileApp({ type: "epubText", payload: { requestId, section, error: true } });
    }
  };

  const findTarget = ({ section, block, offset }: Position) => {
    const spineIndex = sectionIndexes[section - 1];
    if (spineIndex === undefined) return null;
    const rendered = findRenderedSection(spineIndex);
    if (!rendered) return spineIndex;
    const textBlock = rendered.blocks[block];
    const range = textBlock && findEpubTextRange(textBlock, offset);
    const frame = rendered.contents.document.defaultView?.frameElement;
    if (!range || !frame) return null;
    const word = range.getClientRects()[0] ?? range.getBoundingClientRect();
    const page = container.getBoundingClientRect();
    const left = frame.getBoundingClientRect().left + word.left;
    // One pixel of play, because columns can sit on fractions of a pixel.
    if (left >= page.left - 1 && left < page.right - 1) return null;
    return rendered.contents.cfiFromRange(range);
  };

  const follow = async (position: Position) => {
    pendingPosition = position;
    if (isDisplaying) return;
    isDisplaying = true;
    try {
      while (pendingPosition) {
        const next = pendingPosition;
        pendingPosition = null;
        const target = isFollowing && !readerLeft ? findTarget(next) : null;
        if (typeof target === "string") await displayEpubLocation<string>(rendition, target);
        else if (target !== null) await displayEpubLocation<number>(rendition, target);
      }
    } catch {
      // The reader shows its own error when a section cannot be displayed. Speech can go on.
    } finally {
      isDisplaying = false;
    }
  };

  return {
    handleMessage: (message: EpubReaderMessage) => {
      if (message.type === "mobileAppEpubTextRequest") void sendText(message.payload);
      else void follow(message.payload);
    },
    readerMoves: () => {
      readerLeft ??= { cfi: visible?.start.cfi ?? null };
      isFollowing = false;
    },
    relocated: (location: EpubLocation, section: number) => {
      visible = location;
      postToMobileApp({ type: "epubReaderState", payload: { section, sectionCount: sectionIndexes.length } });
      if (!readerLeft) return;
      const hasMoved = readerLeft.cfi !== location.start.cfi;
      readerLeft = null;
      if (hasMoved) postToMobileApp({ type: "epubReaderMoved" });
      else isFollowing = true;
    },
    close: () => postToMobileApp({ type: "epubReaderState", payload: null }),
  };
};
