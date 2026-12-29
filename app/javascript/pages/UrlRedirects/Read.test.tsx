// @vitest-environment happy-dom

import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import Read, {
  isEpubLocation,
  isStoredMediaLocation,
  canResumePdfFromLocation,
  downloadEpubArchive,
  ensureDefiniteReaderHeight,
  leaveReader,
  syncPinnedReaderHeight,
} from "./Read";
import { truncateToWords } from "./readerLimits";

const mocks = vi.hoisted(() => {
  const linkServiceOptions: Record<string, unknown>[] = [];

  return {
    createEpub: vi.fn(),
    trackMediaLocationChanged: vi.fn(),
    usePage: vi.fn(),
    getDocument: vi.fn(),
    // Shared pdfjs harness state. The module mocks below are hoisted above any test, so the
    // constructors have to read these lazily rather than close over a per-test object.
    on: vi.fn<(type: string, listener: (event: { pageNumber: number }) => void) => void>(),
    off: vi.fn<(type: string, listener: (event: { pageNumber: number }) => void) => void>(),
    navigatePdf: vi.fn<(pageNumber: number) => void>(),
    setScrollMode: vi.fn<(mode: number) => void>(),
    emitPdf: vi.fn<(type: string, event?: { pageNumber: number }) => void>(),
    viewer: {
      cleanup: vi.fn(),
      setDocument: vi.fn(),
      currentScaleValue: "",
      currentScale: 1,
      pdfDocument: { numPages: 3 },
    },
    // Copy of pdf.js's LinkTarget, which the module mock replaces.
    LinkTarget: { NONE: 0, SELF: 1, BLANK: 2, PARENT: 3, TOP: 4 },
    linkServiceOptions,
  };
});

vi.mock("@inertiajs/react", () => ({ usePage: mocks.usePage }));
vi.mock("$app/data/media_location", () => ({ trackMediaLocationChanged: mocks.trackMediaLocationChanged }));
vi.mock("epubjs", () => ({ default: mocks.createEpub }));
// The reader imports pdfjs lazily inside the effect; stub both dynamic modules so the tests never
// fetch a real worker or parse a real PDF. EventBus / PDFLinkService / PDFSinglePageViewer are
// called with `new`, so they are declared as classes here and each one hands back the shared
// harness object the assertions inspect.
vi.mock("pdfjs-dist/legacy/build/pdf.mjs", () => ({
  getDocument: mocks.getDocument,
  GlobalWorkerOptions: { workerSrc: "" },
}));
vi.mock("pdfjs-dist/legacy/build/pdf.worker.mjs?url", () => ({ default: "worker.js" }));
vi.mock("pdfjs-dist/legacy/web/pdf_viewer.mjs", () => {
  const viewer = {
    EventBus: class {
      listeners = new Map<string, Set<(event: { pageNumber: number }) => void>>();
      constructor() {
        mocks.emitPdf.mockImplementation((type, event = { pageNumber: 1 }) => this.dispatch(type, event));
      }
      on(type: string, listener: (event: { pageNumber: number }) => void) {
        mocks.on(type, listener);
        const listeners = this.listeners.get(type) ?? new Set();
        listeners.add(listener);
        this.listeners.set(type, listeners);
      }
      off(type: string, listener: (event: { pageNumber: number }) => void) {
        mocks.off(type, listener);
        this.listeners.get(type)?.delete(listener);
      }
      dispatch(type: string, event: { pageNumber: number }) {
        this.listeners.get(type)?.forEach((listener) => listener(event));
      }
    },
    LinkTarget: mocks.LinkTarget,
    PDFLinkService: class {
      constructor(options: Record<string, unknown>) {
        mocks.linkServiceOptions.push(options);
      }
      setViewer = vi.fn();
      setDocument = vi.fn();
    },
    ScrollMode: { VERTICAL: 0, PAGE: 3 },
    PDFSinglePageViewer: class {
      eventBus: { dispatch: (type: string, event: { pageNumber: number }) => void };
      pageNumber = 1;
      constructor({ eventBus }: { eventBus: { dispatch: (type: string, event: { pageNumber: number }) => void } }) {
        this.eventBus = eventBus;
        mocks.navigatePdf.mockImplementation((pageNumber) => {
          this.currentPageNumber = pageNumber;
        });
      }
      cleanup = mocks.viewer.cleanup;
      setDocument(document: { numPages: number } | null) {
        mocks.viewer.setDocument(document);
        this.pdfDocument = document;
      }
      currentScaleValue = "";
      currentScale = 1;
      pdfDocument: { numPages: number } | null = null;
      get currentPageNumber() {
        return this.pageNumber;
      }
      set currentPageNumber(pageNumber: number) {
        if (!this.pdfDocument || pageNumber === this.pageNumber) return;
        this.pageNumber = pageNumber;
        this.eventBus.dispatch("pagechanging", { pageNumber });
      }
    },
  };
  return {
    ...viewer,
    PDFViewer: class extends viewer.PDFSinglePageViewer {
      set scrollMode(mode: number) {
        mocks.setScrollMode(mode);
      }
    },
  };
});

type Listener = (...args: unknown[]) => void;

const buildEpubHarness = () => {
  const listeners = new Map<string, Set<Listener>>();
  const emit = (type: string, ...args: unknown[]) => {
    for (const listener of listeners.get(type) ?? []) listener(...args);
  };
  const on = vi.fn((type: string, listener: Listener) => {
    const typeListeners = listeners.get(type) ?? new Set<Listener>();
    typeListeners.add(listener);
    listeners.set(type, typeListeners);
  });
  const off = vi.fn((type: string, listener: Listener) => listeners.get(type)?.delete(listener));
  const location = {
    start: { index: 4, cfi: "epubcfi(/6/10!/4/2/1:0)", displayed: { page: 1, total: 2 } },
    end: { index: 4, cfi: "epubcfi(/6/10!/4/2/8:0)", displayed: { page: 1, total: 2 } },
    atStart: false,
    atEnd: false,
  };
  const spineSections = Array.from({ length: 10 }, (_, index) => ({ index, linear: true }));
  const rendition = {
    display: vi.fn(() =>
      Promise.resolve().then(() => {
        emit("relocated", location);
      }),
    ),
    next: vi.fn(() => Promise.resolve()),
    prev: vi.fn(() => Promise.resolve()),
    getContents: vi.fn(() => [{}]),
    hooks: { content: { register: vi.fn() } },
    location,
    on,
    off,
    themes: {
      fontSize: vi.fn(),
      register: vi.fn(),
      select: vi.fn(),
    },
  };
  const book = {
    archive: {
      urlCache: {},
    },
    destroy: vi.fn(),
    loaded: { spine: Promise.resolve(Array.from({ length: 10 }, () => ({ linear: "yes" }))) },
    locations: {
      generate: vi.fn(() => Promise.resolve([location.start.cfi, location.end.cfi])),
      percentageFromCfi: vi.fn<(cfi: string) => number | null>(() => 0.42),
    },
    open: vi.fn(() => Promise.resolve()),
    opened: Promise.resolve(),
    renderTo: vi.fn(() => rendition),
    resources: { replacementUrls: [] },
    spine: {
      each: vi.fn((callback: (section: { index: number; linear: boolean }) => void) => spineSections.forEach(callback)),
      hooks: { serialize: { register: vi.fn() } },
    },
  };
  return { book, emit, listeners, location, rendition, spineSections };
};

const readerProps = (overrides: Record<string, unknown> = {}) => ({
  file_type: "epub",
  latest_media_location: {
    cfi: "epubcfi(/6/10!/4/2/1:0)",
    location: 42,
    timestamp: "2026-07-20T12:00:00.000Z",
  },
  product_file_id: "epub-file",
  purchase_id: "purchase",
  read_id: `read-${crypto.randomUUID()}`,
  title: "Reader test",
  url: "https://files.example.test/book.epub?signature=1",
  url_redirect_id: "redirect",
  ...overrides,
});

describe("PDF progress compatibility", () => {
  it("accepts page cookies and rejects EPUB or media progress", () => {
    expect(canResumePdfFromLocation({ location: 8 })).toBe(true);
    expect(canResumePdfFromLocation({ location: 8, unit: "page_number" })).toBe(true);
    expect(canResumePdfFromLocation({ location: 4, cfi: "epubcfi(/6/8!/4/2/1:0)" })).toBe(false);
    expect(canResumePdfFromLocation({ location: 42, unit: "percentage" })).toBe(false);
    expect(canResumePdfFromLocation({ location: 120, unit: "seconds" })).toBe(false);
  });
});

describe("PDF reader teardown", () => {
  // The reader imports pdfjs lazily; the EventBus/viewer constructors are declared in the hoisted
  // vi.mock above and hand back the shared mocks.* spies. This only builds the per-test document,
  // whose resolution the tests drive by hand to exercise the unmount-during-load race.
  const buildPdfDocument = () => {
    const destroy = vi.fn(() => Promise.resolve());
    let resolveDocument: ((value: { numPages: number; destroy: typeof destroy }) => void) | undefined;
    const promise = new Promise<{ numPages: number; destroy: typeof destroy }>((resolve) => {
      resolveDocument = resolve;
    });
    return {
      destroy,
      resolve: () => resolveDocument?.({ numPages: 3, destroy }),
      getDocument: vi.fn(() => ({ promise })),
    };
  };

  let pdf: ReturnType<typeof buildPdfDocument>;

  beforeEach(() => {
    pdf = buildPdfDocument();
    mocks.getDocument.mockImplementation(pdf.getDocument);
    mocks.usePage.mockReturnValue({ props: readerProps({ file_type: "pdf", latest_media_location: null }) });
  });

  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("removes its event-bus handlers and cleans up the viewer on unmount", async () => {
    // Regression for #6433: the handlers and the viewer were created inside useRunOnce with no
    // teardown, so navigating away from the reader left them attached for the page's lifetime.
    const { unmount } = render(<Read />);

    await waitFor(() => expect(mocks.on).toHaveBeenCalledWith("pagesinit", expect.any(Function)));
    expect(mocks.off).not.toHaveBeenCalled();

    unmount();

    expect(mocks.off).toHaveBeenCalledWith("pagesinit", expect.any(Function));
    expect(mocks.off).toHaveBeenCalledWith("pagerender", expect.any(Function));
    expect(mocks.off).toHaveBeenCalledWith("pagechanging", expect.any(Function));
    expect(mocks.viewer.cleanup).toHaveBeenCalled();
  });

  it.each(["pagesinit", "pagerender", "pagechanging"])(
    "removes the %s handler by the same reference it registered",
    async (eventName) => {
      // eventBus.off is a no-op against a different function object, so anonymous handlers could
      // never actually be removed.
      render(<Read />);

      await waitFor(() => expect(mocks.on).toHaveBeenCalledWith(eventName, expect.any(Function)));
      const registered = new Set<unknown>();
      for (const [type, listener] of mocks.on.mock.calls) {
        if (type === eventName) registered.add(listener);
      }

      cleanup();

      // Every removed handler must be one of the exact function objects that was registered.
      const removed: unknown[] = [];
      for (const [type, listener] of mocks.off.mock.calls) {
        if (type === eventName) removed.push(listener);
      }
      expect(removed).toHaveLength(1);
      expect(registered.has(removed[0])).toBe(true);
    },
  );

  it("destroys a document that finishes loading after the reader closed", async () => {
    // getDocument resolves after unmount: without the cancellation flag the parsed PDF would be
    // handed to a dead viewer and never released.
    const { unmount } = render(<Read />);

    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    unmount();

    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });

    expect(pdf.destroy).toHaveBeenCalled();
    expect(mocks.viewer.setDocument).not.toHaveBeenCalled();
  });

  it("destroys the document on unmount once it has been loaded", async () => {
    const { unmount } = render(<Read />);

    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });
    expect(mocks.viewer.setDocument).toHaveBeenCalled();
    expect(pdf.destroy).not.toHaveBeenCalled();

    unmount();

    expect(pdf.destroy).toHaveBeenCalled();
  });

  it("opens a link inside the PDF in a new tab instead of replacing the reader", async () => {
    // The hoisted mock collects constructor options across tests.
    mocks.linkServiceOptions.length = 0;

    render(<Read />);

    await waitFor(() => expect(mocks.linkServiceOptions).toHaveLength(1));
    expect(mocks.linkServiceOptions.map((options) => options.externalLinkTarget)).toEqual([mocks.LinkTarget.BLANK]);
  });

  it("synchronizes navigation and saves progress after an internal PDF destination changes the page", async () => {
    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });
    act(() => mocks.emitPdf("pagesinit"));
    expect(screen.getByText("1 of 3")).toBeDefined();
    mocks.trackMediaLocationChanged.mockClear();

    act(() => mocks.navigatePdf(3));

    expect(document.querySelector(".pagination")?.textContent).toBe("3 of 3");
    expect(mocks.trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: 3 }));
    expect(screen.getByRole("button", { name: "Next" }).hasAttribute("disabled")).toBe(true);
    expect(screen.getByRole("button", { name: "Previous" }).hasAttribute("disabled")).toBe(false);
    expect(mocks.trackMediaLocationChanged).toHaveBeenCalledTimes(1);
    const slider = screen.getByRole("slider");
    expect(slider instanceof HTMLInputElement && slider.value).toBe("3");
    fireEvent.click(screen.getByRole("button", { name: "Previous" }));
    expect(document.querySelector(".pagination")?.textContent).toBe("2 of 3");
    expect(mocks.trackMediaLocationChanged).toHaveBeenCalledTimes(2);
    expect(mocks.trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: 2 }));
  });

  it("shows the page count when the browser replaced the counter's text before the PDF loaded", async () => {
    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());

    // What an in-page translator does: the text on screen is no longer the node React updates.
    const counter = document.querySelector(".pagination");
    if (!counter) throw new Error("page counter is missing");
    expect(counter.textContent).toBe("1 of 0");
    const walker = document.createTreeWalker(counter, NodeFilter.SHOW_TEXT);
    let lastText = walker.nextNode();
    for (let node = lastText; node; node = walker.nextNode()) lastText = node;
    lastText?.parentNode?.replaceChild(lastText.cloneNode(), lastText);

    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });
    act(() => mocks.emitPdf("pagesinit"));
    expect(document.querySelector(".pagination")?.textContent).toBe("1 of 3");

    act(() => mocks.navigatePdf(2));
    expect(document.querySelector(".pagination")?.textContent).toBe("2 of 3");
  });

  it.each([null, 2, 3])("initializes and saves server resume page %s once", async (location) => {
    mocks.usePage.mockReturnValue({
      props: readerProps({
        file_type: "pdf",
        latest_media_location: location === null ? null : { location, timestamp: new Date().toISOString() },
      }),
    });
    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });

    act(() => mocks.emitPdf("pagesinit"));

    const expected = location === 2 ? 2 : 1;
    expect(document.querySelector(".pagination")?.textContent).toBe(`${expected} of 3`);
    expect(mocks.trackMediaLocationChanged).toHaveBeenCalledTimes(1);
    expect(mocks.trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: expected }));
  });

  it("reads the viewer's current page for rapid navigation and slider changes", async () => {
    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });
    act(() => mocks.emitPdf("pagesinit"));
    mocks.trackMediaLocationChanged.mockClear();

    act(() => {
      fireEvent.keyDown(window, { key: "ArrowRight" });
      fireEvent.keyDown(window, { key: "ArrowRight" });
    });

    expect(document.querySelector(".pagination")?.textContent).toBe("3 of 3");
    expect(mocks.trackMediaLocationChanged).toHaveBeenCalledTimes(2);
    fireEvent.change(screen.getByRole("slider"), { target: { value: "1" } });
    expect(document.querySelector(".pagination")?.textContent).toBe("1 of 3");
    expect(mocks.trackMediaLocationChanged).toHaveBeenCalledTimes(3);
    expect(mocks.trackMediaLocationChanged).toHaveBeenLastCalledWith(expect.objectContaining({ location: 1 }));
    fireEvent.keyDown(window, { key: "ArrowLeft" });
    expect(mocks.trackMediaLocationChanged).toHaveBeenCalledTimes(3);
  });

  it("resumes a guest from the cookie saved by an internal destination without sending purchase progress", async () => {
    const readId = `read-${crypto.randomUUID()}`;
    mocks.usePage.mockReturnValue({
      props: readerProps({ file_type: "pdf", purchase_id: null, latest_media_location: null, read_id: readId }),
    });
    const view = render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });
    act(() => mocks.emitPdf("pagesinit"));
    act(() => mocks.navigatePdf(2));
    expect(document.querySelector(".pagination")?.textContent).toBe("2 of 3");
    expect(mocks.trackMediaLocationChanged).not.toHaveBeenCalled();
    view.unmount();
    mocks.getDocument.mockClear();

    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });
    act(() => mocks.emitPdf("pagesinit"));

    expect(document.querySelector(".pagination")?.textContent).toBe("2 of 3");
    expect(mocks.trackMediaLocationChanged).not.toHaveBeenCalled();
  });
});

describe("PDF reader failure state", () => {
  const buildPdfDocument = () => {
    const destroy = vi.fn(() => Promise.resolve());
    let resolveDocument: ((value: { numPages: number; destroy: typeof destroy }) => void) | undefined;
    let rejectDocument: ((reason: Error) => void) | undefined;
    const promise = new Promise<{ numPages: number; destroy: typeof destroy }>((resolve, reject) => {
      resolveDocument = resolve;
      rejectDocument = reject;
    });
    return {
      destroy,
      getDocument: vi.fn(() => ({ promise })),
      reject: (reason: Error) => rejectDocument?.(reason),
      resolve: () => resolveDocument?.({ numPages: 3, destroy }),
    };
  };

  // The lazy pdf.js imports resolve over several microtask ticks, which fake timers do not advance.
  const flushMicrotasks = async () => {
    for (let i = 0; i < 10; i += 1) await Promise.resolve();
  };

  let pdf: ReturnType<typeof buildPdfDocument>;

  beforeEach(() => {
    pdf = buildPdfDocument();
    mocks.getDocument.mockImplementation(pdf.getDocument);
    mocks.usePage.mockReturnValue({ props: readerProps({ file_type: "pdf", latest_media_location: null }) });
  });

  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("shows the recovery error when the document cannot be loaded", async () => {
    // A rejected signed URL, a failed worker fetch or an unparseable file all reject here, and
    // without a handler the loading overlay covered the reader for the page's lifetime.
    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());

    await act(async () => {
      pdf.reject(new Error("Unexpected server response (403)"));
      await Promise.resolve();
    });

    expect((await screen.findByRole("alert")).textContent).toContain("We couldn't open this PDF");
    expect(screen.queryByText("One moment while we prepare your reading experience")).toBeNull();
    expect(mocks.viewer.cleanup).toHaveBeenCalled();
  });

  it("releases a loaded document the viewer cannot use and shows the recovery error", async () => {
    mocks.viewer.setDocument.mockImplementationOnce(() => {
      throw new Error("PDF page container is detached");
    });
    render(<Read />);
    await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
    await act(async () => {
      pdf.resolve();
      await Promise.resolve();
    });

    expect((await screen.findByRole("alert")).textContent).toContain("We couldn't open this PDF");
    expect(pdf.destroy).toHaveBeenCalled();
  });

  it("surfaces the failure when the document never arrives", async () => {
    vi.useFakeTimers();
    try {
      render(<Read />);
      await act(async () => {
        await flushMicrotasks();
      });
      expect(screen.queryByText("We couldn't open this PDF")).toBeNull();

      await act(async () => {
        vi.advanceTimersByTime(60_000);
      });

      expect(screen.getByText("We couldn't open this PDF")).toBeTruthy();
      expect(screen.queryByText("One moment while we prepare your reading experience")).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it("clears the deadline message when a slow document does arrive", async () => {
    vi.useFakeTimers();
    try {
      render(<Read />);
      await act(async () => {
        await flushMicrotasks();
      });
      await act(async () => {
        vi.advanceTimersByTime(60_000);
      });
      expect(screen.getByText("We couldn't open this PDF")).toBeTruthy();

      await act(async () => {
        pdf.resolve();
        await flushMicrotasks();
      });
      act(() => mocks.emitPdf("pagesinit"));

      expect(screen.queryByText("We couldn't open this PDF")).toBeNull();
      expect(screen.queryByText("One moment while we prepare your reading experience")).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  describe("PDF reader controls", () => {
    beforeEach(() => {
      window.localStorage.clear();
    });

    afterEach(() => {
      cleanup();
      vi.clearAllMocks();
      vi.restoreAllMocks();
    });

    const openReader = async (overrides: Record<string, unknown>) => {
      mocks.usePage.mockReturnValue({
        props: readerProps({ file_type: "pdf", latest_media_location: null, ...overrides }),
      });
      const view = render(<Read />);
      await waitFor(() => expect(mocks.getDocument).toHaveBeenCalled());
      await act(async () => {
        pdf.resolve();
        await Promise.resolve();
      });
      act(() => mocks.emitPdf("pagesinit"));
      return view;
    };

    const copy = (selection: string) => {
      // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- the handler only calls toString()
      vi.spyOn(window, "getSelection").mockReturnValue({ toString: () => selection } as Selection);
      const setData = vi.fn();
      const event = new Event("copy", { bubbles: true, cancelable: true });
      Object.defineProperty(event, "clipboardData", { value: { setData } });
      document.body.dispatchEvent(event);
      return { event, setData };
    };

    it("keeps the single-page viewer and offers no toggle when the feature is off", async () => {
      await openReader({});
      fireEvent.click(screen.getByLabelText("Appearance"));

      expect(screen.queryByText("Continuous scroll")).toBeNull();
      expect(mocks.setScrollMode).not.toHaveBeenCalled();
      expect(document.querySelector("style[media='print']")).toBeNull();
      expect(copy("one two three").event.defaultPrevented).toBe(false);
    });

    it("starts on a single page, switches to continuous scroll and remembers it", async () => {
      await openReader({ continuous_scroll_enabled: true });
      expect(mocks.setScrollMode).toHaveBeenLastCalledWith(3);

      fireEvent.click(screen.getByLabelText("Appearance"));
      fireEvent.click(screen.getByLabelText("Continuous scroll"));

      expect(mocks.setScrollMode).toHaveBeenLastCalledWith(0);
      cleanup();
      pdf = buildPdfDocument();
      mocks.getDocument.mockReset().mockImplementation(pdf.getDocument);
      mocks.setScrollMode.mockClear();
      await openReader({ continuous_scroll_enabled: true });
      expect(mocks.setScrollMode).toHaveBeenLastCalledWith(0);
    });

    it("cuts a copy to the seller's word limit and releases the listener on close", async () => {
      const view = await openReader({ copy_word_limit: 2 });

      const { event, setData } = copy("one, two three four");
      expect(event.defaultPrevented).toBe(true);
      expect(setData).toHaveBeenCalledWith("text/plain", "one, two");

      view.unmount();
      expect(copy("one two three").event.defaultPrevented).toBe(false);
    });

    it("prints only the current page, or nothing, as the seller chose", async () => {
      const view = await openReader({ print_limit: "current_page" });
      const printCss = () => document.querySelector("style[media='print']")?.textContent;
      expect(printCss()).toContain('.page[data-page-number="1"] * { visibility: visible');
      act(() => mocks.emitPdf("pagechanging", { pageNumber: 2 }));
      expect(printCss()).toContain('.page[data-page-number="2"] * { visibility: visible');
      // Taking the other pages out of the layout would scroll the reader back to page 1.
      expect(printCss()).not.toContain("display: none");
      view.unmount();

      pdf = buildPdfDocument();
      mocks.getDocument.mockReset().mockImplementation(pdf.getDocument);
      await openReader({ print_limit: "none" });
      expect(printCss()).toBe("body { display: none !important; }");
    });
  });
});

describe("EPUB reader lifecycle", () => {
  let harness: ReturnType<typeof buildEpubHarness>;

  beforeEach(() => {
    vi.stubGlobal(
      "fetch",
      vi.fn(() => Promise.resolve(new Response(new Uint8Array([1, 2, 3]), { headers: { "content-length": "3" } }))),
    );
    harness = buildEpubHarness();
    mocks.createEpub.mockReturnValue(harness.book);
    mocks.usePage.mockReturnValue({ props: readerProps() });
    mocks.trackMediaLocationChanged.mockResolvedValue(undefined);
  });

  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
    vi.unstubAllGlobals();
  });

  it("tells the mobile app where the book is, when the reader turns a page, and when the book closes", async () => {
    const postMessage = vi.fn<(message: string) => void>();
    vi.stubGlobal("ReactNativeWebView", { postMessage });
    const lastMessage = () => postMessage.mock.calls.at(-1)?.[0];
    const { unmount } = render(<Read />);
    await waitFor(() =>
      expect(lastMessage()).toBe(
        JSON.stringify({ type: "epubReaderState", payload: { section: 5, sectionCount: 10 } }),
      ),
    );

    fireEvent.click(screen.getByRole("button", { name: "Next" }));
    harness.location.start.cfi = "epubcfi(/6/10!/4/2/8:0)";
    act(() => harness.emit("relocated", harness.location));
    expect(lastMessage()).toBe(JSON.stringify({ type: "epubReaderMoved" }));

    unmount();
    expect(lastMessage()).toBe(JSON.stringify({ type: "epubReaderState", payload: null }));
  });

  it("resumes from the server CFI and persists visible reading progress", async () => {
    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalledWith("epubcfi(/6/10!/4/2/1:0)"));
    expect(harness.book.open).toHaveBeenCalledWith(expect.any(ArrayBuffer));
    expect(harness.book.spine.hooks.serialize.register).toHaveBeenCalledWith(expect.any(Function));
    expect(harness.book.locations.generate).not.toHaveBeenCalled();
    expect(mocks.trackMediaLocationChanged).not.toHaveBeenCalled();

    harness.location.start.cfi = "epubcfi(/6/10!/4/2/8:0)";
    act(() => harness.emit("relocated", harness.location));
    await waitFor(() =>
      expect(mocks.trackMediaLocationChanged).toHaveBeenCalledWith(
        expect.objectContaining({ epubCfi: harness.location.start.cfi, location: 40 }),
      ),
    );
  });

  it("treats an out-of-range legacy section as stale after replacement", async () => {
    mocks.usePage.mockReturnValue({
      props: readerProps({
        latest_media_location: {
          cfi: null,
          location: 100,
          timestamp: "2026-07-20T12:00:00.000Z",
          unit: "page_number",
        },
      }),
    });

    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalledWith(undefined));
  });

  it("shows the first spread without generating a whole-book location map", async () => {
    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    expect(screen.queryByText("One moment while we prepare your reading experience")).toBeNull();
    expect(harness.book.locations.generate).not.toHaveBeenCalled();
  });

  it("aborts an EPUB download when streamed bytes exceed the limit", async () => {
    const cancel = vi.fn();
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array([1, 2]));
        controller.enqueue(new Uint8Array([3, 4]));
      },
      cancel,
    });
    vi.mocked(fetch).mockResolvedValueOnce(new Response(stream, { headers: { "content-length": "3" } }));

    await expect(
      downloadEpubArchive("https://files.example.test/large.epub", new AbortController().signal, 3),
    ).rejects.toThrow("EPUB archive exceeds the reader memory limit");
    expect(cancel).toHaveBeenCalledOnce();
  });

  it("waits for packaged resource replacement before rendering", async () => {
    let resolveOpened: () => void = () => undefined;
    harness.book.opened = new Promise<void>((resolve) => {
      resolveOpened = resolve;
    });
    render(<Read />);

    await waitFor(() => expect(harness.book.open).toHaveBeenCalled());
    expect(harness.book.renderTo).not.toHaveBeenCalled();

    resolveOpened();
    await waitFor(() => expect(harness.book.renderTo).toHaveBeenCalled());
  });

  it("waits for relocation before settling initial fallback progress", async () => {
    mocks.usePage.mockReturnValue({ props: readerProps({ latest_media_location: null }) });
    harness.rendition.display.mockImplementation(() => Promise.resolve());
    Object.assign(harness.rendition, { location: undefined });
    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    await waitFor(() => expect(screen.queryByText("One moment while we prepare your reading experience")).toBeNull());
    expect(mocks.trackMediaLocationChanged).not.toHaveBeenCalled();
    expect(screen.queryByText("Sorry, this EPUB could not be opened.")).toBeNull();

    act(() => harness.emit("relocated", harness.location));
    await waitFor(() => expect(mocks.trackMediaLocationChanged).toHaveBeenCalled());
  });

  it("does not overwrite stored progress before the reader moves", async () => {
    const { unmount } = render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    unmount();

    expect(mocks.trackMediaLocationChanged).not.toHaveBeenCalled();
  });

  it("replaces a rejected stored CFI with the fallback start location", async () => {
    harness.rendition.display.mockRejectedValueOnce(new Error("Stored CFI is invalid"));
    harness.location.start.index = 0;
    harness.location.start.cfi = "epubcfi(/6/2!/4/2/1:0)";
    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalledTimes(2));
    await waitFor(() =>
      expect(mocks.trackMediaLocationChanged).toHaveBeenCalledWith(
        expect.objectContaining({ epubCfi: harness.location.start.cfi, location: 0 }),
      ),
    );
  });

  it("persists completion for a one-spread EPUB", async () => {
    mocks.usePage.mockReturnValue({ props: readerProps({ latest_media_location: null }) });
    harness.book.loaded.spine = Promise.resolve([{ linear: "yes" }]);
    harness.spineSections.splice(0, harness.spineSections.length, { index: 0, linear: true });
    harness.location.start.index = 0;
    harness.location.start.displayed = { page: 1, total: 1 };
    harness.location.atEnd = true;
    render(<Read />);

    await waitFor(() =>
      expect(mocks.trackMediaLocationChanged).toHaveBeenCalledWith(
        expect.objectContaining({ epubCfi: harness.location.start.cfi, location: 100 }),
      ),
    );
  });

  it("persists visible-page progress for an image-only EPUB", async () => {
    harness.book.loaded.spine = Promise.resolve([{ linear: "yes" }]);
    harness.spineSections.splice(0, harness.spineSections.length, { index: 0, linear: true });
    harness.location.start.displayed = { page: 1, total: 4 };
    harness.location.start.index = 0;
    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    harness.location.start.cfi = "epubcfi(/6/2!/4/2/4:0)";
    harness.location.start.displayed = { page: 2, total: 4 };
    act(() => harness.emit("relocated", harness.location));

    await waitFor(() =>
      expect(mocks.trackMediaLocationChanged).toHaveBeenCalledWith(expect.objectContaining({ location: 25 })),
    );
  });

  it("persists completion for a one-spread image EPUB", async () => {
    harness.book.loaded.spine = Promise.resolve([{ linear: "yes" }]);
    harness.spineSections.splice(0, harness.spineSections.length, { index: 0, linear: true });
    harness.location.start.index = 0;
    harness.location.start.displayed = { page: 1, total: 1 };
    harness.location.atEnd = true;
    render(<Read />);

    await waitFor(() =>
      expect(mocks.trackMediaLocationChanged).toHaveBeenCalledWith(
        expect.objectContaining({ epubCfi: harness.location.start.cfi, location: 100 }),
      ),
    );
  });

  it("ignores non-linear spine entries in image-only progress", async () => {
    harness.book.loaded.spine = Promise.resolve(Array.from({ length: 4 }, () => ({ linear: "yes" })));
    harness.spineSections.splice(
      0,
      harness.spineSections.length,
      { index: 0, linear: false },
      { index: 1, linear: true },
      { index: 2, linear: false },
      { index: 3, linear: true },
    );
    harness.location.start.index = 1;
    harness.location.start.displayed = { page: 1, total: 1 };
    render(<Read />);

    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    expect(screen.getByText("1 of 2")).toBeDefined();
    fireEvent.change(screen.getByLabelText("Section"), { target: { value: "2" } });
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalledWith(3));

    harness.location.start.cfi = "epubcfi(/6/8!/4/2/1:0)";
    harness.location.start.index = 3;
    act(() => harness.emit("relocated", harness.location));

    await waitFor(() =>
      expect(mocks.trackMediaLocationChanged).toHaveBeenCalledWith(expect.objectContaining({ location: 50 })),
    );
  });

  it("registers iframe-safe themes and updates the active rendition", async () => {
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());

    expect(harness.rendition.themes.register).toHaveBeenCalledWith(
      "dark",
      expect.objectContaining({
        "body.dark": { "background-color": "#121212 !important", color: "#e6e6e6 !important" },
      }),
    );
    fireEvent.click(screen.getByLabelText("Appearance"));
    fireEvent.click(await screen.findByRole("radio", { name: "Dark" }));

    expect(harness.rendition.themes.select).toHaveBeenLastCalledWith("dark");
  });

  it("moves the background choice with the arrow keys from a single tab stop", async () => {
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    fireEvent.click(screen.getByLabelText("Appearance"));
    const light = await screen.findByRole("radio", { name: "Light" });

    expect(screen.getAllByRole("radio").map((radio) => radio.tabIndex)).toEqual([0, -1, -1]);

    fireEvent.keyDown(light, { key: "ArrowDown" });

    expect(document.activeElement).toBe(screen.getByRole("radio", { name: "Sepia" }));
    expect(harness.rendition.themes.select).toHaveBeenLastCalledWith("sepia");
    expect(harness.rendition.next).not.toHaveBeenCalled();
  });

  it("does not turn pages when a reader control handles an arrow key", async () => {
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());

    fireEvent.keyDown(screen.getByLabelText("Section"), { key: "ArrowRight" });
    expect(harness.rendition.next).not.toHaveBeenCalled();

    fireEvent.keyDown(window, { key: "ArrowRight" });
    expect(harness.rendition.next).toHaveBeenCalledOnce();
  });

  it("shows a recovery error when epub.js emits displayerror and leaves display pending", async () => {
    harness.rendition.display.mockImplementation(() => new Promise(() => undefined));
    mocks.usePage.mockReturnValue({ props: readerProps({ latest_media_location: null }) });
    render(<Read />);
    await waitFor(() => expect(harness.listeners.get("displayerror")?.size).toBe(1));

    act(() => harness.emit("displayerror", new Error("Spine document is missing")));

    expect((await screen.findByRole("alert")).textContent).toContain("We couldn't open this EPUB");
    expect(harness.book.destroy).toHaveBeenCalledOnce();
  });

  it("keeps displayerror recovery active after the first section opens", async () => {
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());

    act(() => harness.emit("displayerror", new Error("Later spine document is missing")));

    expect((await screen.findByRole("alert")).textContent).toContain("We couldn't open this EPUB");
    expect(harness.book.destroy).toHaveBeenCalledOnce();
  });

  it("shows recovery when patched epub.js propagates a next-page load failure", async () => {
    harness.rendition.next.mockRejectedValue(new Error("Unable to load next section"));
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());

    fireEvent.click(screen.getByRole("button", { name: "Next" }));

    expect((await screen.findByRole("alert")).textContent).toContain("We couldn't open this EPUB");
    expect(harness.book.destroy).toHaveBeenCalledOnce();
  });

  it("destroys the epub.js book when the reader unmounts", async () => {
    const { unmount } = render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());

    unmount();

    expect(harness.book.destroy).toHaveBeenCalledOnce();
  });

  it("destroys resources created when opening finishes after unmount", async () => {
    let resolveOpen: () => void = () => undefined;
    harness.book.open = vi.fn(
      () =>
        new Promise<void>((resolve) => {
          resolveOpen = resolve;
        }),
    );
    const { unmount } = render(<Read />);
    await waitFor(() => expect(harness.book.open).toHaveBeenCalled());

    unmount();
    expect(harness.book.destroy).toHaveBeenCalledOnce();

    resolveOpen();
    await waitFor(() => expect(harness.book.destroy).toHaveBeenCalledTimes(2));
    expect(harness.book.renderTo).not.toHaveBeenCalled();
  });

  it("destroys the epub.js book before a full-page navigation", async () => {
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());

    window.dispatchEvent(new Event("pagehide"));

    expect(harness.book.destroy).toHaveBeenCalledOnce();
  });

  it("keeps the reader alive when pagehide enters the back-forward cache", async () => {
    const { unmount } = render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    const pageHide = new Event("pagehide");
    Object.defineProperty(pageHide, "persisted", { value: true });

    window.dispatchEvent(pageHide);

    expect(harness.book.destroy).not.toHaveBeenCalled();
    unmount();
    expect(harness.book.destroy).toHaveBeenCalledOnce();
  });

  it("renders the book into a container with a definite pixel height", async () => {
    // The container is pinned before epub.js measures it, and the pin has to survive the re-render
    // that hides the loading overlay. happy-dom has no layout, so the reading area measures zero and
    // the pin falls back to the viewport here; real pagination needs the local reader capture.
    render(<Read />);
    await waitFor(() => expect(harness.rendition.display).toHaveBeenCalled());
    await waitFor(() => expect(screen.queryByText("One moment while we prepare your reading experience")).toBeNull());

    const container = document.querySelector('[role="document"] > div');
    if (!(container instanceof HTMLElement)) throw new Error("reader container is not an element");
    expect(container.style.height).toBe(`${window.innerHeight}px`);
  });

  it("lays the reader out in a definite-height flex column", async () => {
    render(<Read />);
    await waitFor(() => expect(harness.book.renderTo).toHaveBeenCalled());

    expect(document.querySelector('[role="application"]')?.className).toContain("h-dvh");
    expect(document.querySelector(".main")?.className).toContain("min-h-0");
  });
});

describe("reader height chain", () => {
  it("pins the reading area's height when the container measures zero", () => {
    const readingArea = document.createElement("div");
    readingArea.setAttribute("role", "document");
    Object.defineProperty(readingArea, "clientHeight", { value: 640, configurable: true });
    const container = document.createElement("div");
    readingArea.appendChild(container);

    expect(ensureDefiniteReaderHeight(container)).toBe(640);
    expect(container.style.height).toBe("640px");
  });

  it("falls back to the viewport when the reading area also measures zero", () => {
    const container = document.createElement("div");

    expect(ensureDefiniteReaderHeight(container)).toBe(window.innerHeight);
    expect(container.style.height).toBe(`${window.innerHeight}px`);
  });

  it("keeps a measurable container's height untouched", () => {
    const container = document.createElement("div");
    Object.defineProperty(container, "clientHeight", { value: 540 });

    expect(ensureDefiniteReaderHeight(container)).toBe(540);
    expect(container.style.height).toBe("");
  });

  it("moves a pinned height with the reading area on resize", () => {
    const readingArea = document.createElement("div");
    readingArea.setAttribute("role", "document");
    Object.defineProperty(readingArea, "clientHeight", { value: 720, configurable: true });
    const container = document.createElement("div");
    container.style.height = "720px";
    readingArea.appendChild(container);
    const release = syncPinnedReaderHeight(container);

    Object.defineProperty(readingArea, "clientHeight", { value: 640, configurable: true });
    window.dispatchEvent(new Event("resize"));
    expect(container.style.height).toBe("640px");

    release();
    Object.defineProperty(readingArea, "clientHeight", { value: 500, configurable: true });
    window.dispatchEvent(new Event("resize"));
    expect(container.style.height).toBe("640px");
  });

  it("repeats the resize when the reading area gets its new height after the event", () => {
    let readingAreaResized = () => {};
    vi.stubGlobal(
      "ResizeObserver",
      class {
        constructor(callback: () => void) {
          readingAreaResized = callback;
        }
        observe() {}
        disconnect() {}
      },
    );
    const readingArea = document.createElement("div");
    readingArea.setAttribute("role", "document");
    const container = document.createElement("div");
    container.style.height = "100%";
    readingArea.appendChild(container);
    Object.defineProperty(readingArea, "clientHeight", { value: 682, configurable: true });
    Object.defineProperty(container, "clientHeight", { get: () => parseInt(container.style.height, 10) });
    const release = syncPinnedReaderHeight(container);
    window.dispatchEvent(new Event("resize"));
    expect(container.style.height).toBe("682px");

    const onResize = vi.fn();
    window.addEventListener("resize", onResize);
    Object.defineProperty(readingArea, "clientHeight", { value: 626, configurable: true });
    readingAreaResized();
    expect(container.style.height).toBe("626px");
    readingAreaResized();
    expect(onResize).toHaveBeenCalledTimes(1);

    window.removeEventListener("resize", onResize);
    release();
    vi.unstubAllGlobals();
  });

  it("leaves an unpinned container alone on resize", () => {
    const container = document.createElement("div");
    const release = syncPinnedReaderHeight(container);

    window.dispatchEvent(new Event("resize"));
    expect(container.style.height).toBe("");

    release();
  });
});

describe("stored and live reading positions", () => {
  const displayed = {
    index: 2,
    href: "ch2.xhtml",
    cfi: "epubcfi(/6/4)",
    location: 3,
    percentage: 0.25,
    displayed: { page: 1, total: 9 },
  };

  it("accepts a complete epub.js location", () => {
    expect(isEpubLocation({ start: displayed, end: displayed, atStart: false, atEnd: false })).toBe(true);
  });

  it("rejects an epub.js location before the first relocation or with a missing field", () => {
    expect(isEpubLocation(undefined)).toBe(false);
    expect(isEpubLocation({ start: displayed, end: displayed, atStart: false })).toBe(false);
    expect(isEpubLocation({ start: { ...displayed, cfi: 4 }, end: displayed, atStart: false, atEnd: false })).toBe(
      false,
    );
  });

  it("accepts stored positions with null or missing fields", () => {
    expect(isStoredMediaLocation({})).toBe(true);
    expect(isStoredMediaLocation({ location: 12, unit: "page_number", timestamp: null, cfi: null })).toBe(true);
  });

  it("rejects stored positions with a wrong field type or an unknown unit", () => {
    expect(isStoredMediaLocation({ location: "12" })).toBe(false);
    expect(isStoredMediaLocation({ unit: "chapters" })).toBe(false);
    expect(isStoredMediaLocation({ unit: null })).toBe(false);
    expect(isStoredMediaLocation([])).toBe(false);
  });
});

describe("leaving the reader", () => {
  afterEach(() => vi.restoreAllMocks());

  it("goes back when the tab has a page to go back to", () => {
    vi.spyOn(window.history, "length", "get").mockReturnValue(2);
    const back = vi.spyOn(window.history, "back").mockImplementation(() => {});
    const close = vi.spyOn(window, "close").mockImplementation(() => {});

    leaveReader();

    expect(back).toHaveBeenCalledOnce();
    expect(close).not.toHaveBeenCalled();
  });

  it("closes a tab that was opened on the reader, where there is nothing to go back to", () => {
    vi.spyOn(window.history, "length", "get").mockReturnValue(1);
    const back = vi.spyOn(window.history, "back").mockImplementation(() => {});
    const close = vi.spyOn(window, "close").mockImplementation(() => {});

    leaveReader();

    expect(close).toHaveBeenCalledOnce();
    expect(back).not.toHaveBeenCalled();
  });
});

describe("truncateToWords", () => {
  it("counts words, including in text written without spaces", () => {
    expect(truncateToWords("one\ntwo  three", 5)).toBe("one\ntwo  three");
    expect(truncateToWords("one\ntwo  three", 2)).toBe("one\ntwo");
    expect(truncateToWords("我喜欢读书", 1).length).toBeLessThan(5);
  });
});
