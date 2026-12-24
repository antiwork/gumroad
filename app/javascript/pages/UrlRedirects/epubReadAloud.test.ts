// @vitest-environment happy-dom

import type { Book, Location as EpubLocation, Rendition } from "epubjs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  collectEpubTextBlocks,
  createEpubReadAloud,
  findEpubTextPosition,
  findEpubTextRange,
} from "$app/pages/UrlRedirects/epubReadAloud";
import { cast } from "$app/utils/cast";

const parse = (body: string, language = "") =>
  new DOMParser().parseFromString(`<html${language}><body>${body}</body></html>`, "text/html");
// happy-dom compares places only in the main document, so the page on the screen is shown there.
const show = (body: string) => {
  document.body.innerHTML = body;
  return document.body;
};
const collect = (body: string) => collectEpubTextBlocks(parse(body).body);
const texts = (body: string) => collect(body).map(({ text }) => text);

describe("collectEpubTextBlocks", () => {
  it("splits headings, paragraphs, list items and lines", () => {
    expect(
      texts("<h1>Title</h1><div>Loose <p>One <em>two</em> three.</p></div><ul><li>A</li><li>B</li></ul><p>C<br>D</p>"),
    ).toEqual(["Title", "Loose", "One two three.", "A", "B", "C", "D"]);
  });

  it("joins white space across elements and drops soft hyphens", () => {
    expect(texts("<p>\n  One \n\t<b> two</b>  un\u00adbroken<i>word</i> </p>")).toEqual(["One two unbrokenword"]);
  });

  it("leaves out what a reader does not see as text", () => {
    expect(
      texts(
        '<p>Read<script>no</script><style>no</style><span hidden>no</span><span aria-hidden="true">no</span></p>' +
          '<span epub:type="pagebreak">12</span><span role="doc-pagebreak">13</span>' +
          "<p><ruby>漢<rp>(</rp><rt>kan</rt><rp>)</rp></ruby>字</p><p> </p>",
      ),
    ).toEqual(["Read", "漢字"]);
  });
});

describe("text positions", () => {
  it("finds every word of the text on the page and back again", () => {
    const blocks = collectEpubTextBlocks(show("<p>One  <em>two</em>\n three</p><p>fo\u00adur five</p>"));
    for (const [index, block] of blocks.entries()) {
      for (const { index: offset } of block.text.matchAll(/\S+/gu)) {
        const range = findEpubTextRange(block, offset);
        expect(range?.toString()).toBe(block.text[offset]);
        expect(range && findEpubTextPosition(blocks, range)).toEqual({ index, offset });
      }
    }
  });

  it("takes the next word for a place between words, and nothing after the last one", () => {
    const body = show("<p>One</p><img><p>two</p>");
    const blocks = collectEpubTextBlocks(body);
    const range = document.createRange();
    range.setStart(body, 1);
    expect(findEpubTextPosition(blocks, range)).toEqual({ index: 1, offset: 0 });
    range.setStart(body, 3);
    expect(findEpubTextPosition(blocks, range)).toBeNull();
  });
});

describe("createEpubReadAloud", () => {
  const postMessage = vi.fn<(message: string) => void>();
  const sent = (type: string) =>
    postMessage.mock.calls
      .map(([message]) => cast<{ type: string; payload: unknown }>(JSON.parse(message)))
      .filter((message) => message.type === type)
      .map(({ payload }) => payload);

  beforeEach(() => vi.stubGlobal("ReactNativeWebView", { postMessage }));
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
    vi.clearAllMocks();
  });

  // Section 1 of the reader is spine item 0, and section 2 is spine item 2. Spine item 0 is on the page.
  const setup = ({ page = 1, language = "" } = {}) => {
    const sections = [
      parse("<p>One two three.</p><p>Four five.</p>", language),
      parse("<p>Notes</p>"),
      parse("<p>Next section.</p>"),
    ];
    const shown = show("<p>One two three.</p><p>Four five.</p>");
    vi.stubGlobal("frameElement", { getBoundingClientRect: () => new DOMRect(0, 0, 900, 100) });
    const container = document.createElement("div");
    container.getBoundingClientRect = () => new DOMRect(0, 0, 300, 100);
    const visibleRange = document.createRange();
    const firstText = shown.querySelector("p")?.firstChild;
    if (firstText) visibleRange.setStart(firstText, 4);
    const rendition = {
      display: vi.fn((_target: unknown) => Promise.resolve()),
      getContents: () => [{ sectionIndex: 0, document, cfiFromRange: (range: Range) => `cfi:${String(range)}` }],
      getRange: () => visibleRange,
      off: () => undefined,
      on: () => undefined,
    };
    const readAloud = createEpubReadAloud({
      book: cast<Book>({
        load: (url: string) => Promise.resolve(sections[Number(url)]),
        packaging: { metadata: { language: "en" } },
        spine: { get: (index: number) => ({ url: String(index) }) },
      }),
      rendition: cast<Rendition>(rendition),
      container,
      sectionIndexes: [0, 2],
    });
    const place = (cfi: string) => cast<EpubLocation>({ start: { index: 0, cfi, displayed: { page, total: 3 } } });
    const request = async (section: number, fromVisible: boolean) => {
      const count = sent("epubText").length;
      readAloud.handleMessage({
        type: "mobileAppEpubTextRequest",
        payload: { requestId: "7", section, fromVisible },
      });
      await vi.waitFor(() => expect(sent("epubText")).toHaveLength(count + 1));
      return sent("epubText").at(-1);
    };
    const progress = async (section: number, block: number, offset: number, wordLeft: number) => {
      const rects = [new DOMRect(wordLeft, 0, 10, 10)];
      vi.spyOn(Range.prototype, "getClientRects").mockReturnValue(cast<DOMRectList>(rects));
      readAloud.handleMessage({ type: "mobileAppEpubProgress", payload: { section, block, offset } });
      await Promise.resolve();
    };
    readAloud.relocated(place("start"), 1);
    return { readAloud, rendition, place, request, progress };
  };

  it("sends the section from the first visible word, with its place in the section", async () => {
    const { request } = setup({ page: 2 });
    expect(sent("epubReaderState")).toEqual([{ section: 1, sectionCount: 2 }]);
    expect(await request(1, true)).toEqual({
      requestId: "7",
      section: 1,
      language: "en",
      blocks: [
        { index: 0, offset: 4, text: "two three." },
        { index: 1, offset: 0, text: "Four five." },
      ],
    });
  });

  it("starts at the first word when the first page of the section is visible", async () => {
    const { request } = setup();
    expect(await request(1, true)).toMatchObject({ blocks: [{ offset: 0, text: "One two three." }, { index: 1 }] });
  });

  it("sends a section that is not on the page, and skips sections outside the reading order", async () => {
    const { request } = setup();
    expect(await request(2, false)).toMatchObject({ section: 2, blocks: [{ index: 0, text: "Next section." }] });
  });

  it("prefers the language of the section to the language of the book", async () => {
    const { request } = setup({ language: ' lang="pt-BR"' });
    expect(await request(1, false)).toMatchObject({ language: "pt-BR" });
  });

  it("reports a section that cannot be read", async () => {
    const { request } = setup();
    expect(await request(9, false)).toEqual({ requestId: "7", section: 9, error: true });
  });

  it("turns the page only when the spoken word is not on it", async () => {
    const { request, progress, rendition } = setup();
    await request(1, true);
    await progress(1, 0, 4, 20);
    expect(rendition.display).not.toHaveBeenCalled();
    await progress(1, 0, 8, 320);
    expect(rendition.display).toHaveBeenLastCalledWith("cfi:t");
    await progress(2, 0, 0, 0);
    expect(rendition.display).toHaveBeenLastCalledWith(2);
  });

  it("does not pull the reader back after they turn the page", async () => {
    const { readAloud, request, progress, place, rendition } = setup();
    await request(1, true);
    readAloud.readerMoves();
    await progress(1, 0, 8, 320);
    readAloud.relocated(place("elsewhere"), 1);
    await progress(1, 0, 8, 320);
    expect(rendition.display).not.toHaveBeenCalled();
    expect(sent("epubReaderMoved")).toHaveLength(1);

    await request(1, true);
    await progress(1, 0, 8, 320);
    expect(rendition.display).toHaveBeenCalledTimes(1);
  });

  it("keeps following when a page turn at the edge of the book goes nowhere", async () => {
    const { readAloud, request, progress, place, rendition } = setup();
    await request(1, true);
    readAloud.readerMoves();
    readAloud.relocated(place("start"), 1);
    expect(sent("epubReaderMoved")).toHaveLength(0);
    await progress(1, 0, 8, 320);
    expect(rendition.display).toHaveBeenCalledTimes(1);
  });

  it("tells the app when the reader closes", () => {
    setup().readAloud.close();
    expect(sent("epubReaderState").at(-1)).toBeNull();
  });
});
