import { ArrowLeft, ArrowRight, SearchMinus, SearchPlus, X } from "@boxicons/react";
import { usePage } from "@inertiajs/react";
import type { Book, Contents, Rendition, Location as EpubLocation } from "epubjs";
import type { PDFDocumentProxy } from "pdfjs-dist/legacy/build/pdf.mjs";
import type { PDFViewer } from "pdfjs-dist/legacy/web/pdf_viewer.mjs";
import * as React from "react";

import { trackMediaLocationChanged } from "$app/data/media_location";
import {
  applyEpubThemeToDocument,
  displayEpubLocation,
  getEpubContentDocuments,
  getEpubProgress,
  getEpubThemeRules,
  getLinearSectionRank,
  sanitizeSerializedEpubSection,
} from "$app/pages/UrlRedirects/epub";
import { createEpubReadAloud } from "$app/pages/UrlRedirects/epubReadAloud";
import { limitCopying, type PrintLimit, printLimitCss } from "$app/pages/UrlRedirects/readerLimits";
import { cast } from "$app/utils/cast";
import { isBoolean, isNumber, isOneOf, isRecord, isString } from "$app/utils/guards";
import { selectAdjacentRadio } from "$app/utils/radioGroupKeyboard";

import { Button } from "$app/components/Button";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { Fieldset, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Range } from "$app/components/ui/Range";
import { Switch } from "$app/components/ui/Switch";
import { useReactNativeMessage } from "$app/components/useReactNativeMessage";
import { WithTooltip } from "$app/components/WithTooltip";
import "pdfjs-dist/legacy/web/pdf_viewer.css";

const zoomLevelMin = 0.1;
const zoomLevelMax = 5.0;

// The whole height of the bar turns the page, and on a phone each arrow is 44px wide. From `sm` up
// the arrows stay close to the page number.
const previousPageClassName = "cursor-pointer px-3 py-4 all-unset sm:pr-0.5 sm:pl-1";
const nextPageClassName = "cursor-pointer px-3 py-4 all-unset sm:pr-4 sm:pl-0.5";

type Props = {
  read_id: string;
  url: string;
  url_redirect_id: string;
  purchase_id: string | null;
  product_file_id: string;
  latest_media_location: {
    location: number;
    timestamp: string;
    cfi?: string | null;
    unit?: "page_number" | "percentage" | "seconds";
  } | null;
  title: string;
  file_type: "pdf" | "epub";
  continuous_scroll_enabled?: boolean;
  copy_word_limit?: number | null;
  print_limit?: PrintLimit | null;
};

const CONTINUOUS_SCROLL_STORAGE_KEY = "pdf_reader_continuous_scroll";

// Storage throws in some private windows and embedded web views; the choice then lasts one visit.
const readContinuousPreference = () => {
  try {
    return window.localStorage.getItem(CONTINUOUS_SCROLL_STORAGE_KEY) === "true";
  } catch {
    return false;
  }
};

// A reader opened in a tab of its own (the seller's View in the product editor) has nothing to go back
// to, so Back closes that tab; a browser lets a page close itself only when its history holds one entry.
export const leaveReader = () => {
  if (window.history.length > 1) window.history.back();
  else window.close();
};

export const MAX_EPUB_ARCHIVE_BYTES = 32 * 1024 * 1024;

export const downloadEpubArchive = async (
  url: string,
  signal: AbortSignal,
  maxBytes = MAX_EPUB_ARCHIVE_BYTES,
): Promise<ArrayBuffer> => {
  const response = await fetch(url, { signal });
  if (!response.ok || !response.body) throw new Error("EPUB download failed");

  const contentLength = response.headers.get("content-length");
  const declaredBytes = Number(contentLength);
  if (contentLength == null || !Number.isSafeInteger(declaredBytes) || declaredBytes <= 0) {
    await response.body.cancel();
    throw new Error("EPUB download size is unavailable");
  }
  if (declaredBytes > maxBytes) {
    await response.body.cancel();
    throw new Error("EPUB archive exceeds the reader memory limit");
  }

  const reader = response.body.getReader();
  const archive = new Uint8Array(declaredBytes);
  let totalBytes = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (totalBytes + value.byteLength > maxBytes) {
        await reader.cancel();
        throw new Error("EPUB archive exceeds the reader memory limit");
      }
      if (totalBytes + value.byteLength > declaredBytes) {
        await reader.cancel();
        throw new Error("EPUB download size did not match storage metadata");
      }
      archive.set(value, totalBytes);
      totalBytes += value.byteLength;
    }
  } finally {
    reader.releaseLock();
  }

  if (totalBytes !== declaredBytes) throw new Error("EPUB download was incomplete");
  return archive.buffer;
};

// The container is an absolutely positioned 100%-height child of the reading area, so the space it
// can actually fill is that area's height — not the viewport, which also holds the menubar and the
// other reader chrome and would let the engines paginate past the fold.
const getReadingAreaHeight = (container: HTMLElement): number => {
  const readingArea = container.closest<HTMLElement>('[role="document"]');
  return readingArea?.clientHeight || window.innerHeight;
};

// epub.js and pdf.js paginate by measuring the element they render into. A percentage height that
// resolves against an indefinite ancestor collapses to 0, and a long chapter then paginates to a
// single spread that clips mid-word, so pin a definite pixel height when the measurement is unusable.
export const ensureDefiniteReaderHeight = (container: HTMLElement): number => {
  const measuredHeight = container.clientHeight;
  if (measuredHeight > 0) return measuredHeight;
  const pinnedHeight = getReadingAreaHeight(container);
  container.style.height = `${pinnedHeight}px`;
  return pinnedHeight;
};

// Both engines re-measure only on a resize event, so a pinned height has to move with the window —
// a pin left at its first value would paginate the next resize against the old reading area.
export const syncPinnedReaderHeight = (container: HTMLElement): (() => void) => {
  const handleResize = () => {
    if (container.style.height) container.style.height = `${getReadingAreaHeight(container)}px`;
  };
  window.addEventListener("resize", handleResize);
  // iOS web views send "resize" before the page has its new height, so both the pin and the engines
  // keep the old one. Send it again once the reading area has really changed.
  const readingArea = container.closest<HTMLElement>('[role="document"]');
  const observer = new ResizeObserver(() => {
    if (container.style.height && readingArea && container.clientHeight !== readingArea.clientHeight)
      window.dispatchEvent(new Event("resize"));
  });
  if (readingArea) observer.observe(readingArea);
  return () => {
    observer.disconnect();
    window.removeEventListener("resize", handleResize);
  };
};

const isDisplayedEpubLocation = (value: unknown) =>
  isRecord(value) &&
  isNumber(value.index) &&
  isString(value.href) &&
  isString(value.cfi) &&
  isNumber(value.location) &&
  isNumber(value.percentage) &&
  isRecord(value.displayed) &&
  isNumber(value.displayed.page) &&
  isNumber(value.displayed.total);

export const isEpubLocation = (value: unknown): value is EpubLocation =>
  isRecord(value) &&
  isDisplayedEpubLocation(value.start) &&
  isDisplayedEpubLocation(value.end) &&
  isBoolean(value.atStart) &&
  isBoolean(value.atEnd);

const getCurrentEpubLocation = (rendition: Rendition): EpubLocation | null => {
  // epub.js types this as always present, but it is undefined until the first
  // relocation event for some books and rendering modes.
  const location: unknown = Reflect.get(rendition, "location");
  return isEpubLocation(location) ? location : null;
};

// The reading position we persist in a cookie so an anonymous (or same-browser)
// reader can pick up where they left off. For PDFs `location` is a page number;
// for EPUBs it is progress from 0 through 100 and `cfi` stores the exact
// position (an EPUB Canonical Fragment Identifier).
type StoredMediaLocation = {
  timestamp?: string | null;
  location?: number | null;
  cfi?: string | null;
  unit?: "page_number" | "percentage" | "seconds";
};

const isNullable = <T,>(value: unknown, check: (value: unknown) => value is T) => value == null || check(value);

export const isStoredMediaLocation = (value: unknown): value is StoredMediaLocation =>
  isRecord(value) &&
  isNullable(value.timestamp, isString) &&
  isNullable(value.location, isNumber) &&
  isNullable(value.cfi, isString) &&
  (value.unit === undefined || isOneOf(value.unit, ["page_number", "percentage", "seconds"]));

export const canResumePdfFromLocation = (location: StoredMediaLocation) =>
  location.location != null && (location.unit === "page_number" || (location.unit == null && location.cfi == null));

const getMediaLocationFromCookies = (readId: string): StoredMediaLocation => {
  const cookieValue = document.cookie
    .split("; ")
    .find((row) => row.startsWith(`${encodeURIComponent(readId)}=`))
    ?.split("=")
    .slice(1)
    .join("=");
  if (cookieValue) {
    try {
      const json: unknown = JSON.parse(decodeURIComponent(cookieValue));
      if (isStoredMediaLocation(json)) return json;
    } catch {
      // Ignore cookies we can't parse — e.g. ones written before values were
      // URI-encoded, or ones truncated by the browser. Resuming from the server
      // location (or the start) is better than crashing the read page.
    }
  }
  return {};
};

// `pagesinit` normally needs only the first ranges of the file, so a minute is generous; the
// deadline surfaces the error state rather than rejecting the document.
const PDF_STALL_DEADLINE_MS = 60_000;

// A browser translator can replace text nodes that React still holds, and React's later updates then
// never reach the screen (the count stayed at "13 of 0"). The key gives each new position a new
// element, so it is always drawn from the current values.
const ReaderPosition = ({ current, total }: { current: number; total: number }) => (
  <div className="pagination" translate="no">
    <span key={`${current}/${total}`}>{`${current} of ${total}`}</span>
  </div>
);

const Read = () => {
  const props = cast<Props>(usePage().props);
  return props.file_type === "epub" ? <EpubReader {...props} /> : <PdfReader {...props} />;
};

const PdfReader = ({
  read_id,
  url,
  url_redirect_id,
  purchase_id,
  product_file_id,
  latest_media_location,
  title,
  file_type,
  continuous_scroll_enabled,
  copy_word_limit,
  print_limit,
}: Props) => {
  const [pageNumber, setPageNumber] = React.useState(1);
  const [pageCount, setPageCount] = React.useState(0);
  const [isLoading, setIsLoading] = React.useState(true);
  const [readerError, setReaderError] = React.useState(false);
  const [pageTooltip, setPageTooltip] = React.useState<{ left: number; pageNumber: number } | null>(null);
  const contentRef = React.useRef<HTMLDivElement>(null);
  const pdfViewerRef = React.useRef<PDFViewer | null>(null);
  const [isContinuous, setIsContinuous] = React.useState(
    () => !!continuous_scroll_enabled && readContinuousPreference(),
  );
  const isContinuousRef = React.useRef(isContinuous);
  const applyScrollModeRef = React.useRef<() => void>(() => undefined);

  const toggleContinuous = (value: boolean) => {
    setIsContinuous(value);
    isContinuousRef.current = value;
    try {
      window.localStorage.setItem(CONTINUOUS_SCROLL_STORAGE_KEY, String(value));
    } catch {
      // Not remembered; the toggle still applies to this visit.
    }
  };

  // After the render that makes the container scrollable, so pdf.js measures the new layout.
  React.useEffect(() => applyScrollModeRef.current(), [isContinuous]);

  React.useEffect(() => (copy_word_limit ? limitCopying(copy_word_limit) : undefined), [copy_word_limit]);

  const updatePage = React.useCallback((val: "previous" | "next" | number) => {
    const viewer = pdfViewerRef.current;
    if (!viewer?.pdfDocument) return;
    const requestedPage =
      val === "next" ? viewer.currentPageNumber + 1 : val === "previous" ? viewer.currentPageNumber - 1 : val;
    viewer.currentPageNumber = Math.max(1, Math.min(requestedPage, viewer.pdfDocument.numPages));
  }, []);

  const zoomIn = () => {
    if (!pdfViewerRef.current) return;
    const newScale = Math.min(zoomLevelMax, Math.ceil(pdfViewerRef.current.currentScale * 1.1 * 10) / 10);
    pdfViewerRef.current.currentScaleValue = newScale.toString();
  };

  const zoomOut = () => {
    if (!pdfViewerRef.current) return;
    const newScale = Math.max(zoomLevelMin, Math.floor((pdfViewerRef.current.currentScale / 1.1) * 10) / 10);
    pdfViewerRef.current.currentScaleValue = newScale.toString();
  };

  // Deliberately a plain useEffect rather than useRunOnce: this registers event-bus handlers and
  // starts async document loading that both have to be undone on unmount, and useRunOnce ignores a
  // returned cleanup (it now warns in development when a callback returns one).
  React.useEffect(() => {
    // getDocument is async, so the reader can be closed before the PDF resolves. Without this flag
    // the continuation would setPageCount/setIsLoading on an unmounted component and hand the
    // document to a viewer nobody can see, keeping the whole parsed PDF in memory.
    let isCancelled = false;
    let teardown: (() => void) | undefined;
    let releaseHeightSync: (() => void) | undefined;

    const showReaderError = () => {
      setIsLoading(false);
      setReaderError(true);
    };

    // A stalled fetch never rejects (pdf.js reports no byte progress on a range-capable stream), so
    // without a deadline the overlay stays up for the life of the page. Armed before the imports
    // below, which are themselves a network window on a first visit.
    const stallTimer = window.setTimeout(showReaderError, PDF_STALL_DEADLINE_MS);

    // Every await below can reject — an expired or rejected signed URL, a failed worker or chunk
    // fetch, a parse failure, an out-of-memory load — and getDocument's rejection used to be
    // unhandled, which left isLoading true and the loading overlay up for good.
    const handleLoadError = () => {
      if (isCancelled) return;
      window.clearTimeout(stallTimer);
      const release = teardown;
      teardown = undefined;
      release?.();
      pdfViewerRef.current = null;
      showReaderError();
    };

    const resumeFromLastLocation = (pageCount: number) => {
      const storedCookieLocation = getMediaLocationFromCookies(read_id);
      const latestMediaLocationFromCookies = canResumePdfFromLocation(storedCookieLocation) ? storedCookieLocation : {};

      if (
        latest_media_location &&
        (!latestMediaLocationFromCookies.timestamp ||
          new Date(latest_media_location.timestamp) > new Date(latestMediaLocationFromCookies.timestamp))
      ) {
        const location = latest_media_location.location;
        updatePage(location >= pageCount ? 1 : location);
      } else if (latestMediaLocationFromCookies.location != null) {
        const location = latestMediaLocationFromCookies.location;
        updatePage(location >= pageCount ? 1 : location);
      } else {
        updatePage(1);
      }
    };

    const showDocument = async () => {
      if (!contentRef.current) return;

      const container = contentRef.current;
      ensureDefiniteReaderHeight(container);
      releaseHeightSync = syncPinnedReaderHeight(container);

      const pdfjs = await import("pdfjs-dist/legacy/build/pdf.mjs");
      pdfjs.GlobalWorkerOptions.workerSrc = cast<{ default: string }>(
        await import("pdfjs-dist/legacy/build/pdf.worker.mjs?url"),
      ).default;

      const viewerModule = await import("pdfjs-dist/legacy/web/pdf_viewer.mjs");
      const { EventBus, LinkTarget, PDFLinkService } = viewerModule;
      // The three dynamic imports above are a real network window on a first visit (the pdf_viewer
      // chunk is not small). Bail before constructing anything if the reader closed during them,
      // or we build a viewer against a detached container, overwrite the ref the cleanup just
      // nulled, and issue the full getDocument fetch anyway.
      if (isCancelled) return;

      const eventBus = new EventBus();
      // pdf.js leaves externalLinkTarget null by default, so an in-PDF link would navigate the
      // current tab away from the reader.
      const pdfLinkService = new PDFLinkService({ eventBus, externalLinkTarget: LinkTarget.BLANK });
      // Only the multi-page viewer can change scroll mode; the single-page one ignores it.
      const Viewer = continuous_scroll_enabled ? viewerModule.PDFViewer : viewerModule.PDFSinglePageViewer;
      const pdfViewer = new Viewer({ container, eventBus, linkService: pdfLinkService });
      pdfLinkService.setViewer(pdfViewer);
      pdfViewerRef.current = pdfViewer;
      const applyScrollMode = () => {
        if (!continuous_scroll_enabled || !pdfViewer.pdfDocument) return;
        const { ScrollMode } = viewerModule;
        pdfViewer.scrollMode = isContinuousRef.current ? ScrollMode.VERTICAL : ScrollMode.PAGE;
      };

      const onPageChange = ({ pageNumber }: { pageNumber: number }) => {
        setPageNumber(pageNumber);
        if (purchase_id) {
          void trackMediaLocationChanged({
            urlRedirectId: url_redirect_id,
            productFileId: product_file_id,
            purchaseId: purchase_id,
            location: pageNumber,
          });
        }
        document.cookie = `${encodeURIComponent(read_id)}=${encodeURIComponent(
          JSON.stringify({ location: pageNumber, timestamp: new Date() }),
        )}`;
      };
      const onPagesInit = () => {
        window.clearTimeout(stallTimer);
        // setDocument resets the scroll mode, so it can only be chosen once the pages exist.
        applyScrollMode();
        applyScrollModeRef.current = applyScrollMode;
        pdfViewer.currentScaleValue = "page-fit";
        setIsLoading(false);
        setReaderError(false);
        const previousPage = pdfViewer.currentPageNumber;
        resumeFromLastLocation(pdfViewerRef.current?.pdfDocument?.numPages ?? 1);
        // Setting the current page to itself does not emit pagechanging.
        if (pdfViewer.currentPageNumber === previousPage) onPageChange({ pageNumber: previousPage });
      };
      const onPageRender = () => {
        for (const page of container.querySelectorAll<HTMLElement>(".page")) page.style.border = "revert";
      };

      eventBus.on("pagesinit", onPagesInit);
      eventBus.on("pagerender", onPageRender);
      eventBus.on("pagechanging", onPageChange);

      // Named handlers so they can be removed by reference — eventBus.off is a no-op against an
      // anonymous function, which is why these were extracted above.
      teardown = () => {
        eventBus.off("pagesinit", onPagesInit);
        eventBus.off("pagerender", onPageRender);
        eventBus.off("pagechanging", onPageChange);
        pdfViewer.cleanup();
      };

      const pdf = await pdfjs.getDocument(url).promise;
      // Closed while the document was downloading and parsing: release it instead of handing it to
      // a viewer that is already gone.
      // eslint-disable-next-line @typescript-eslint/no-unnecessary-condition -- set by the effect's cleanup closure, which the compiler cannot see from here
      if (isCancelled) {
        void pdf.destroy();
        return;
      }

      // The document itself has to be destroyed on unmount, not just detached from the viewer.
      const previousTeardown = teardown;
      teardown = () => {
        // setDocument(null) is the real teardown, not cleanup(): in pdfjs's own source it
        // dispatches "pagesdestroy", then calls _cancelRendering() and _resetView(). cleanup()
        // only resets pages whose rendering has already FINISHED, so on an unmount that lands
        // mid-render the in-flight render task would be rejected by destroy() below and logged as
        // a renderView error.
        //
        // The bundled implementation checks `if (!pdfDocument) return` immediately after resetting,
        // so null is its detach path — but the .d.ts types the parameter as a required
        // PDFDocumentProxy, so this needs the cast.
        // eslint-disable-next-line @typescript-eslint/consistent-type-assertions
        pdfViewer.setDocument(null as unknown as PDFDocumentProxy);
        previousTeardown();
        void pdf.destroy();
      };

      setPageCount(pdf.numPages);
      pdfViewer.setDocument(pdf);
      pdfLinkService.setDocument(pdf, null);
    };
    void showDocument().catch(handleLoadError);

    return () => {
      isCancelled = true;
      window.clearTimeout(stallTimer);
      releaseHeightSync?.();
      teardown?.();
      pdfViewerRef.current = null;
      applyScrollModeRef.current = () => undefined;
    };
  }, []);

  React.useEffect(() => {
    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === "ArrowLeft") {
        updatePage("previous");
      } else if (e.key === "ArrowRight") {
        updatePage("next");
      }
    };

    window.addEventListener("keydown", handleKeyDown);
    return () => {
      window.removeEventListener("keydown", handleKeyDown);
    };
  }, [updatePage]);

  return (
    <div style={{ display: "contents" }}>
      {readerError ? <ReaderErrorOverlay fileType={file_type} /> : isLoading ? <ReaderLoadingOverlay /> : null}
      {print_limit ? <style media="print">{printLimitCss(print_limit, pageNumber)}</style> : null}
      <div
        role="application"
        className="scoped-tailwind-preflight flex h-screen flex-col supports-[height:100dvh]:h-dvh"
      >
        <div role="menubar" className="flex text-sm md:text-base">
          <div className="border-r">
            <button aria-label="Back" onClick={leaveReader} className="cursor-pointer p-4 all-unset">
              <X className="size-5" />
            </button>
          </div>
          <div className="flex flex-1 items-center border-r p-4">
            <h1 className="truncate">{title}</h1>
          </div>
          <Popover>
            <PopoverTrigger aria-label="Appearance" className="border-r p-4">
              <SearchPlus className="size-5" />
            </PopoverTrigger>
            <PopoverContent>
              <Fieldset>
                <FieldsetTitle>Appearance</FieldsetTitle>
                <div>
                  <Button size="icon" className="mr-2" aria-label="Zoom out" onClick={zoomOut}>
                    <SearchMinus className="size-5" />
                  </Button>
                  <Button size="icon" aria-label="Zoom in" onClick={zoomIn}>
                    <SearchPlus className="size-5" />
                  </Button>
                </div>
              </Fieldset>
              {continuous_scroll_enabled ? (
                <Switch
                  checked={isContinuous}
                  onChange={(e) => toggleContinuous(e.target.checked)}
                  label="Continuous scroll"
                />
              ) : null}
            </PopoverContent>
          </Popover>
          <div className="flex items-center pl-4 whitespace-nowrap tabular-nums">
            <ReaderPosition current={pageNumber} total={pageCount} />
            <button
              className={previousPageClassName}
              aria-label="Previous"
              onClick={() => updatePage("previous")}
              disabled={pageNumber === 1 || pageCount === 1}
            >
              <ArrowLeft className="size-5" />
            </button>
            <button
              className={nextPageClassName}
              aria-label="Next"
              onClick={() => updatePage("next")}
              disabled={pageNumber === pageCount || pageCount === 1}
            >
              <ArrowRight className="size-5" />
            </button>
          </div>
        </div>

        <WithTooltip
          tip={pageTooltip ? `Page ${pageTooltip.pageNumber}` : null}
          className="z-20 grid"
          tooltipProps={{ style: { left: pageTooltip?.left, pointerEvents: "none" } }}
          onMouseMove={(e) => {
            const width = e.currentTarget.offsetWidth;
            const percent = Math.ceil((100 * e.clientX) / width) / 100;
            const pageNumber = Math.floor(percent * (pageCount - 1)) + 1;
            setPageTooltip({ left: e.clientX, pageNumber });
          }}
          onMouseLeave={() => setPageTooltip(null)}
        >
          <Range
            min={1}
            max={pageCount}
            value={pageNumber}
            onChange={(e) => updatePage(parseInt(e.target.value, 10))}
            progress={((pageNumber - 1) / (pageCount - 1)) * 100}
          />
        </WithTooltip>

        <div className="main relative min-h-0 flex-1 overflow-auto bg-background" role="document">
          <div className="pdf-reader-container">
            <div
              ref={contentRef}
              // pdf.js follows the scroll position of this element to render pages and track the current one.
              style={{
                position: "absolute",
                height: "100%",
                width: "100%",
                overflow: isContinuous ? "auto" : undefined,
              }}
            >
              <div className="pdfViewer"></div>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
};

// The reading themes a buyer can pick for EPUB content. These style the book's
// own text (inside the epub.js iframe), independently of the app's light/dark
// mode, because readers often want e.g. a sepia book page in a dark app.
const epubThemes = {
  light: { label: "Light", background: "#ffffff", color: "#000000", link: "#146ef5", surface: "#f4f4f0" },
  sepia: { label: "Sepia", background: "#f4ecd8", color: "#5b4636", link: "#754d24", surface: "#e8dcc0" },
  dark: { label: "Dark", background: "#121212", color: "#e6e6e6", link: "#8ab4ff", surface: "#242424" },
} as const;
type EpubThemeName = keyof typeof epubThemes;

const epubFontSizeMin = 70;
const epubFontSizeMax = 200;
const epubFontSizeStep = 10;

const EpubReader = ({
  read_id,
  url,
  url_redirect_id,
  purchase_id,
  product_file_id,
  latest_media_location,
  title,
  file_type,
}: Props) => {
  const [sectionNumber, setSectionNumber] = React.useState(1);
  const [sectionCount, setSectionCount] = React.useState(0);
  const [isLoading, setIsLoading] = React.useState(true);
  const [readerError, setReaderError] = React.useState(false);
  const [fontSize, setFontSize] = React.useState(100);
  const [theme, setTheme] = React.useState<EpubThemeName>("light");
  const contentRef = React.useRef<HTMLDivElement>(null);
  const renditionRef = React.useRef<Rendition | null>(null);
  const cleanupReaderRef = React.useRef<() => void>(() => undefined);
  const themeRef = React.useRef<EpubThemeName>("light");
  const linearSectionIndexesRef = React.useRef<number[]>([]);
  const readAloudRef = React.useRef<ReturnType<typeof createEpubReadAloud> | null>(null);

  useReactNativeMessage((data) => {
    if (data.type === "mobileAppEpubTextRequest" || data.type === "mobileAppEpubProgress")
      readAloudRef.current?.handleMessage(data);
  });

  const handleReaderError = React.useCallback(() => {
    cleanupReaderRef.current();
    renditionRef.current = null;
    setIsLoading(false);
    setReaderError(true);
  }, []);

  const persistLocation = React.useCallback(
    (progress: number, cfi: string | null) => {
      if (purchase_id) {
        void trackMediaLocationChanged({
          urlRedirectId: url_redirect_id,
          productFileId: product_file_id,
          purchaseId: purchase_id,
          location: progress,
          epubCfi: cfi,
        });
      }
      // CFIs can contain semicolons, which document.cookie treats as attribute
      // separators — URI-encode the value so it round-trips intact.
      document.cookie = `${encodeURIComponent(read_id)}=${encodeURIComponent(
        JSON.stringify({
          location: progress,
          cfi,
          unit: "percentage",
          timestamp: new Date(),
        }),
      )}`;
    },
    [purchase_id, url_redirect_id, product_file_id, read_id],
  );

  const turnPage = React.useCallback(
    (direction: "previous" | "next") => {
      const rendition = renditionRef.current;
      if (!rendition) return;
      readAloudRef.current?.readerMoves();
      void (direction === "next" ? rendition.next() : rendition.prev()).catch(handleReaderError);
    },
    [handleReaderError],
  );

  const goToSection = (newSectionNumber: number) => {
    if (!renditionRef.current || sectionCount === 0) return;
    const clamped = Math.max(1, Math.min(newSectionNumber, sectionCount));
    const spineIndex = linearSectionIndexesRef.current[clamped - 1];
    if (spineIndex == null) return;
    readAloudRef.current?.readerMoves();
    // epub.js accepts a raw 0-based spine index as a display target.
    void displayEpubLocation(renditionRef.current, spineIndex).catch(handleReaderError);
  };

  const updateFontSize = (size: number) => {
    setFontSize(size);
    renditionRef.current?.themes.fontSize(`${size}%`);
  };

  const updateTheme = (name: EpubThemeName) => {
    themeRef.current = name;
    setTheme(name);
    const rendition = renditionRef.current;
    if (!rendition) return;
    rendition.themes.select(name);
    for (const document of getEpubContentDocuments(rendition)) applyEpubThemeToDocument(document, epubThemes[name]);
  };

  React.useEffect(() => {
    let book: Book | null = null;
    let cancelled = false;
    let releaseHeightSync: (() => void) | undefined;
    const archiveDownloadController = new AbortController();
    const isCancelled = () => cancelled;
    const destroyBook = () => {
      const openedBook = book;
      book = null;
      openedBook?.destroy();
    };
    const cleanupReader = () => {
      cancelled = true;
      archiveDownloadController.abort();
      renditionRef.current = null;
      readAloudRef.current?.close();
      readAloudRef.current = null;
      destroyBook();
    };
    cleanupReaderRef.current = cleanupReader;
    const handlePageHide = (event: PageTransitionEvent) => {
      if (!event.persisted) {
        archiveDownloadController.abort();
        destroyBook();
      }
    };

    // React runs the returned cleanup for Inertia transitions. A full browser
    // navigation tears down the document instead, so release epub.js resources
    // explicitly while the page's blob URL registry is still reachable.
    window.addEventListener("pagehide", handlePageHide);

    const showBook = async () => {
      const container = contentRef.current;
      if (!container) return;

      try {
        // ProductFile#size is seller-writeable and may be missing, so enforce
        // the compressed limit against the bytes received from storage.
        const [archive, { default: ePub }] = await Promise.all([
          downloadEpubArchive(url, archiveDownloadController.signal),
          import("epubjs"),
        ]);
        if (isCancelled()) return;

        // Passing the bounded buffer also avoids a second, unbounded XHR inside
        // epub.js. Its patched archive stream bounds actual inflated bytes.
        const openedBook = ePub();
        book = openedBook;
        await openedBook.open(archive);
        if (isCancelled()) {
          // The request can finish after an Inertia transition and create new
          // archive blob URLs after the first cleanup. Destroy again once the
          // asynchronous open has settled so those late resources are freed.
          openedBook.destroy();
          return;
        }
        // `open()` returns once the package is unpacked, while `opened` waits
        // for archive URLs and rewritten stylesheets. Rendering before that
        // point would make the sanitizer remove valid packaged resources.
        await openedBook.opened;
        if (isCancelled()) {
          openedBook.destroy();
          return;
        }
        // Register after open(), when epub.js has installed its own archive
        // substitution hook. Sanitization must see the resulting blob/data
        // URLs or it cannot distinguish packaged files from network paths.
        openedBook.spine.hooks.serialize.register(sanitizeSerializedEpubSection);

        const spineItems = await openedBook.loaded.spine;
        const totalSections = spineItems.length;
        const linearSectionIndexes: number[] = [];
        openedBook.spine.each((section: { index: number; linear: boolean }) => {
          if (section.linear) linearSectionIndexes.push(section.index);
        });
        if (linearSectionIndexes.length === 0) {
          linearSectionIndexes.push(...Array.from({ length: totalSections }, (_, index) => index));
        }
        const linearSectionCount = linearSectionIndexes.length;
        linearSectionIndexesRef.current = linearSectionIndexes;
        setSectionCount(linearSectionCount);

        // Pin the container before epub.js measures it: a collapsed box would otherwise be
        // paginated against for the whole session.
        ensureDefiniteReaderHeight(container);
        releaseHeightSync = syncPinnedReaderHeight(container);
        const rendition = openedBook.renderTo(container, { width: "100%", height: "100%" });
        renditionRef.current = rendition;
        const readAloud = createEpubReadAloud({
          book: openedBook,
          rendition,
          container,
          sectionIndexes: linearSectionIndexes,
        });
        readAloudRef.current = readAloud;
        rendition.hooks.content.register((contents: Contents) => {
          contents.on("linkClicked", readAloud.readerMoves);
        });
        let isInitialFallbackSuppressed = true;
        let suppressedInitialCfi: string | null = null;
        let lastRelocatedLocation: EpubLocation | null = null;
        let isFallbackSettlementPending = false;
        let pendingFallbackResumeCfi: string | null = null;

        for (const [name, epubTheme] of Object.entries(epubThemes)) {
          rendition.themes.register(name, getEpubThemeRules(name, epubTheme));
        }
        const applyCurrentTheme = () => {
          const currentTheme = themeRef.current;
          rendition.themes.select(currentTheme);
          for (const document of getEpubContentDocuments(rendition)) {
            applyEpubThemeToDocument(document, epubThemes[currentTheme]);
          }
        };
        rendition.on("rendered", applyCurrentTheme);
        applyCurrentTheme();

        // "relocated" fires for page turns, jumps, and resizes. Persist a real
        // book-wide percentage for progress UI and the CFI for exact resume.
        const persistEpubLocation = (location: EpubLocation) => {
          if (cancelled) return;
          lastRelocatedLocation = location;
          const linearSectionIndex = getLinearSectionRank(location.start.index, linearSectionIndexes);
          setSectionNumber(linearSectionIndex + 1);
          readAloud.relocated(location, linearSectionIndex + 1);
          if (isFallbackSettlementPending) {
            const fallbackResumeCfi = pendingFallbackResumeCfi;
            isFallbackSettlementPending = false;
            isInitialFallbackSuppressed = false;
            suppressedInitialCfi = null;
            if (fallbackResumeCfi && !location.atEnd) return;
          }
          if (isInitialFallbackSuppressed && suppressedInitialCfi === null) {
            suppressedInitialCfi = location.start.cfi;
            return;
          }
          if (isInitialFallbackSuppressed && location.start.cfi === suppressedInitialCfi) return;
          isInitialFallbackSuppressed = false;
          suppressedInitialCfi = null;
          persistLocation(getEpubProgress(location, linearSectionIndex, linearSectionCount), location.start.cfi);
        };
        rendition.on("relocated", persistEpubLocation);
        // Key events inside the book iframe do not bubble to the window.
        rendition.on("keydown", (e: KeyboardEvent) => {
          if (e.key === "ArrowLeft") turnPage("previous");
          else if (e.key === "ArrowRight") turnPage("next");
        });

        const cookieLocation = getMediaLocationFromCookies(read_id);
        const serverIsFresher =
          latest_media_location &&
          (!cookieLocation.timestamp || new Date(latest_media_location.timestamp) > new Date(cookieLocation.timestamp));
        const resumeLocation = serverIsFresher ? latest_media_location : cookieLocation;
        const completedPercentage = resumeLocation.unit === "percentage" && resumeLocation.location === 100;
        const resumeCfi = completedPercentage ? null : resumeLocation.cfi;
        const legacyLocation = resumeLocation.unit === "page_number" ? resumeLocation.location : null;
        const legacySection =
          !resumeCfi &&
          legacyLocation != null &&
          Number.isInteger(legacyLocation) &&
          legacyLocation >= 1 &&
          legacyLocation <= totalSections
            ? legacyLocation - 1
            : null;
        let fellBackToStart = false;

        try {
          if (resumeCfi) await displayEpubLocation<string>(rendition, resumeCfi);
          else if (legacySection != null) await displayEpubLocation<number>(rendition, legacySection);
          else await displayEpubLocation<string>(rendition);
        } catch (error) {
          if (!resumeCfi && legacySection == null) throw error;
          // A CFI or legacy section may become invalid when a seller replaces
          // an EPUB. Falling back to the first page keeps it readable.
          fellBackToStart = true;
          await displayEpubLocation<string>(rendition);
        }
        rendition.on("displayerror", handleReaderError);
        if (!isCancelled()) setIsLoading(false);

        const settleWithoutContentLocations = () => {
          const fallbackResumeCfi = fellBackToStart ? null : resumeCfi;
          const location = lastRelocatedLocation ?? getCurrentEpubLocation(rendition);
          if (!location) {
            isFallbackSettlementPending = true;
            pendingFallbackResumeCfi = fallbackResumeCfi ?? null;
            return;
          }
          isInitialFallbackSuppressed = false;
          suppressedInitialCfi = null;
          if (!fallbackResumeCfi || location.atEnd) persistEpubLocation(location);
        };
        settleWithoutContentLocations();
      } catch {
        if (!cancelled) {
          cleanupReader();
          setIsLoading(false);
          setReaderError(true);
        }
      }
    };
    void showBook();

    return () => {
      window.removeEventListener("pagehide", handlePageHide);
      releaseHeightSync?.();
      linearSectionIndexesRef.current = [];
      cleanupReader();
      if (cleanupReaderRef.current === cleanupReader) cleanupReaderRef.current = () => undefined;
    };
  }, [handleReaderError, latest_media_location, persistLocation, read_id, turnPage, url]);

  React.useEffect(() => {
    const handleKeyDown = (e: KeyboardEvent) => {
      const target = e.target;
      if (
        e.defaultPrevented ||
        (target instanceof Element &&
          target.closest(
            "a, button, input, select, textarea, [contenteditable='true'], [role='button'], [role='radio'], [role='slider']",
          ))
      )
        return;
      if (e.key === "ArrowLeft") turnPage("previous");
      else if (e.key === "ArrowRight") turnPage("next");
    };

    window.addEventListener("keydown", handleKeyDown);
    return () => {
      window.removeEventListener("keydown", handleKeyDown);
    };
  }, [turnPage]);

  return (
    <div style={{ display: "contents" }}>
      {readerError ? <ReaderErrorOverlay fileType={file_type} /> : isLoading ? <ReaderLoadingOverlay /> : null}
      <div
        role="application"
        className="scoped-tailwind-preflight flex h-screen flex-col supports-[height:100dvh]:h-dvh"
      >
        <div role="menubar" className="flex text-sm md:text-base">
          <div className="border-r">
            <button aria-label="Back" onClick={leaveReader} className="cursor-pointer p-4 all-unset">
              <X className="size-5" />
            </button>
          </div>
          <div className="flex flex-1 items-center border-r p-4">
            <h1 className="truncate">{title}</h1>
          </div>
          <Popover>
            <PopoverTrigger aria-label="Appearance" className="border-r p-4">
              <SearchPlus className="size-5" />
            </PopoverTrigger>
            <PopoverContent>
              <Fieldset>
                <FieldsetTitle>Text size</FieldsetTitle>
                <div className="flex items-center gap-2">
                  <Button
                    size="icon"
                    aria-label="Decrease text size"
                    onClick={() => updateFontSize(Math.max(epubFontSizeMin, fontSize - epubFontSizeStep))}
                  >
                    <SearchMinus className="size-5" />
                  </Button>
                  <span className="tabular-nums">{fontSize}%</span>
                  <Button
                    size="icon"
                    aria-label="Increase text size"
                    onClick={() => updateFontSize(Math.min(epubFontSizeMax, fontSize + epubFontSizeStep))}
                  >
                    <SearchPlus className="size-5" />
                  </Button>
                </div>
              </Fieldset>
              <Fieldset>
                <FieldsetTitle>Background</FieldsetTitle>
                <div role="radiogroup" aria-label="Background" className="flex gap-2" onKeyDown={selectAdjacentRadio}>
                  {Object.entries(epubThemes).map(([name, { label, background, color }]) => (
                    <button
                      key={name}
                      role="radio"
                      aria-checked={theme === name}
                      tabIndex={theme === name ? 0 : -1}
                      aria-label={label}
                      onClick={() => updateTheme(cast<EpubThemeName>(name))}
                      className="cursor-pointer rounded border p-2 all-unset"
                      style={{
                        background,
                        color,
                        borderColor: theme === name ? "var(--accent)" : "var(--border)",
                        borderWidth: theme === name ? 2 : 1,
                        borderStyle: "solid",
                      }}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </Fieldset>
            </PopoverContent>
          </Popover>
          <div className="flex items-center pl-4 whitespace-nowrap tabular-nums">
            <ReaderPosition current={sectionNumber} total={sectionCount} />
            <button
              className={previousPageClassName}
              aria-label="Previous"
              onClick={() => turnPage("previous")}
              disabled={sectionCount === 0}
            >
              <ArrowLeft className="size-5" />
            </button>
            <button
              className={nextPageClassName}
              aria-label="Next"
              onClick={() => turnPage("next")}
              disabled={sectionCount === 0}
            >
              <ArrowRight className="size-5" />
            </button>
          </div>
        </div>

        {sectionCount > 1 ? (
          <div className="z-20 grid">
            <Range
              min={1}
              max={sectionCount}
              value={sectionNumber}
              aria-label="Section"
              onChange={(e) => goToSection(parseInt(e.target.value, 10))}
              progress={((sectionNumber - 1) / (sectionCount - 1)) * 100}
            />
          </div>
        ) : null}

        <div
          className="main relative min-h-0 flex-1 overflow-auto"
          role="document"
          style={{ background: epubThemes[theme].background }}
        >
          <div ref={contentRef} style={{ position: "absolute", height: "100%", width: "100%" }} />
        </div>
      </div>
    </div>
  );
};

const ReaderLoadingOverlay = () => (
  <div
    style={{
      position: "absolute",
      height: "100%",
      width: "100%",
      backgroundColor: "var(--body-bg)",
      zIndex: "var(--z-index-tooltip)",
      display: "flex",
      flexDirection: "column",
      gap: "var(--spacer-2)",
      justifyContent: "center",
      alignItems: "center",
      textAlign: "center",
    }}
  >
    <h3>One moment while we prepare your reading experience</h3>
  </div>
);

const ReaderErrorOverlay = ({ fileType }: { fileType: Props["file_type"] }) => (
  <div
    role="alert"
    className="scoped-tailwind-preflight absolute flex size-full flex-col items-center justify-center gap-4 bg-background p-6 text-center"
    style={{ zIndex: "var(--z-index-tooltip)" }}
  >
    <h3>We couldn&apos;t open this {fileType === "epub" ? "EPUB" : "PDF"}</h3>
    <p>You can try loading it again or go back to your files.</p>
    <div className="flex gap-3">
      <Button onClick={leaveReader}>Back</Button>
      <Button color="primary" onClick={() => location.reload()}>
        Try again
      </Button>
    </div>
  </div>
);

Read.loggedInUserLayout = true;
export default Read;
