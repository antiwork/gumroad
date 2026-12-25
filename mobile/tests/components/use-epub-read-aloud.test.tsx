import { useEpubReadAloud } from "@/components/use-epub-read-aloud";
import { detectLanguage } from "@/modules/pdf-text";
import { act, renderHook } from "@testing-library/react-native";
import * as Speech from "expo-speech";
import type { WebView } from "react-native-webview";

type SpeechCallbacks = {
  language?: string;
  onStart: () => void;
  onBoundary: (event: { charIndex: number }) => void;
  onDone: () => void;
  onStopped: () => void;
};
type Block = { index: number; offset: number; text: string };

let mockCurrentSpeech: { text: string; options: SpeechCallbacks } | null = null;

jest.mock("@/modules/pdf-text", () => ({
  detectLanguage: jest.fn(async () => null),
  startSpeechAudio: jest.fn(async () => {}),
  endSpeechAudio: jest.fn(async () => {}),
  addSpeechAudioLostListener: jest.fn(() => ({ remove: jest.fn() })),
}));
jest.mock("expo-speech", () => ({
  speak: jest.fn((text, options) => {
    mockCurrentSpeech = { text, options };
    options.onStart();
  }),
  stop: jest.fn(async () => {
    const stopped = mockCurrentSpeech;
    mockCurrentSpeech = null;
    stopped?.options.onStopped();
  }),
}));
jest.mock("expo-secure-store", () => ({
  getItemAsync: jest.fn(async () => null),
  setItemAsync: jest.fn(async () => {}),
}));
jest.mock("expo-keep-awake", () => ({
  activateKeepAwakeAsync: jest.fn(async () => {}),
  deactivateKeepAwake: jest.fn(async () => {}),
}));
jest.mock("react-native-track-player", () => ({
  __esModule: true,
  default: { pause: jest.fn(async () => {}), addEventListener: jest.fn(() => ({ remove: jest.fn() })) },
  Event: { PlaybackPlayWhenReadyChanged: "playback-play-when-ready-changed" },
}));
jest.mock("@sentry/react-native", () => ({ captureException: jest.fn() }));

const advance = (ms = 0) => act(async () => void (await jest.advanceTimersByTimeAsync(ms)));
const finishPassage = async () => {
  await act(async () => {
    const finished = mockCurrentSpeech;
    mockCurrentSpeech = null;
    finished!.options.onDone();
    await jest.advanceTimersByTimeAsync(0);
  });
};
const long = (name: string) => `${name} ${"word ".repeat(40)}ends here.`;

const setup = async () => {
  const postMessage = jest.fn<void, [string]>();
  const webViewRef = { current: { postMessage } as unknown as WebView };
  const { result } = renderHook(() => useEpubReadAloud(webViewRef));
  const receive = async (message: object) => {
    act(() => void result.current.handleMessage(message));
    await advance();
  };
  const sent = (type: string) =>
    postMessage.mock.calls.map(([message]) => JSON.parse(message)).filter((message) => message.type === type);
  const lastRequest = () => sent("mobileAppEpubTextRequest").at(-1).payload;
  const answer = (blocks: Block[], language: string | null = "en") =>
    receive({
      type: "epubText",
      payload: { requestId: lastRequest().requestId, section: lastRequest().section, blocks, language },
    });
  const showSection = (section: number, sectionCount = 3) =>
    receive({ type: "epubReaderState", payload: { section, sectionCount } });
  await showSection(2);
  act(() => result.current.play());
  await advance();
  return { result, receive, sent, lastRequest, answer, showSection };
};

describe("useEpubReadAloud", () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.clearAllMocks();
    mockCurrentSpeech = null;
  });
  afterEach(() => jest.useRealTimers());

  it("reads from the visible place and reports each word where the book has it", async () => {
    const { result, sent, lastRequest, answer } = await setup();
    expect(lastRequest()).toMatchObject({ section: 2, fromVisible: true });

    await answer([
      { index: 4, offset: 30, text: `${long("First")} ${long("Second")}` },
      { index: 5, offset: 0, text: "Heading" },
    ]);
    expect(result.current.status).toBe("playing");
    expect(mockCurrentSpeech).toMatchObject({ text: long("First"), options: { language: "en" } });
    act(() => mockCurrentSpeech!.options.onBoundary({ charIndex: 6 }));
    await finishPassage();
    expect(mockCurrentSpeech?.text).toBe(long("Second"));
    await finishPassage();
    expect(mockCurrentSpeech?.text).toBe("Heading");

    expect(sent("mobileAppEpubProgress").map(({ payload }) => payload)).toEqual([
      { section: 2, block: 4, offset: 30 },
      { section: 2, block: 4, offset: 36 },
      { section: 2, block: 4, offset: 30 + long("First").length + 1 },
      { section: 2, block: 5, offset: 0 },
    ]);
  });

  it("goes on with the next section from its start, and stops after the last one", async () => {
    const { result, lastRequest, answer } = await setup();
    await answer([{ index: 0, offset: 0, text: "Section two." }]);
    await finishPassage();
    expect(lastRequest()).toMatchObject({ section: 3, fromVisible: false });

    await answer([{ index: 0, offset: 0, text: "Section three." }]);
    expect(mockCurrentSpeech?.text).toBe("Section three.");
    await finishPassage();
    expect(result.current).toMatchObject({ status: "idle", problem: null });
  });

  it("skips a section with nothing to read", async () => {
    const { lastRequest, answer } = await setup();
    await answer([{ index: 0, offset: 0, text: "***" }]);
    expect(lastRequest()).toMatchObject({ section: 3, fromVisible: false });
  });

  it("starts again from the new place after the reader moves, once the page turns settle", async () => {
    const { sent, receive, lastRequest, answer, showSection } = await setup();
    await answer([{ index: 0, offset: 0, text: "Section two." }]);

    await showSection(3);
    await receive({ type: "epubReaderMoved" });
    await advance(200);
    await showSection(1);
    await receive({ type: "epubReaderMoved" });
    await advance(200);
    expect(sent("mobileAppEpubTextRequest")).toHaveLength(1);

    await advance(300);
    expect(sent("mobileAppEpubTextRequest")).toHaveLength(2);
    expect(lastRequest()).toMatchObject({ section: 1, fromVisible: true });
    await answer([{ index: 7, offset: 0, text: "Section one." }]);
    expect(mockCurrentSpeech?.text).toBe("Section one.");
  });

  it("resumes at the same word, or at the visible place when the reader moved while it was paused", async () => {
    const { result, sent, receive, lastRequest, answer } = await setup();
    await answer([{ index: 0, offset: 0, text: "Some words to read." }]);
    act(() => mockCurrentSpeech!.options.onBoundary({ charIndex: 5 }));
    act(() => result.current.pause());
    await advance();
    act(() => result.current.play());
    await advance();
    expect(mockCurrentSpeech?.text).toBe("words to read.");
    expect(sent("mobileAppEpubTextRequest")).toHaveLength(1);

    act(() => result.current.pause());
    await receive({ type: "epubReaderMoved" });
    await advance(1000);
    expect(result.current.status).toBe("paused");
    act(() => result.current.play());
    await advance();
    expect(sent("mobileAppEpubTextRequest")).toHaveLength(2);
    expect(lastRequest()).toMatchObject({ section: 2, fromVisible: true });
  });

  it("trusts the language of the text over the one the book declares, but not on short text", async () => {
    jest.mocked(detectLanguage).mockResolvedValue("fr");
    const { answer } = await setup();
    await answer([{ index: 0, offset: 0, text: "Court." }], "en-GB");
    expect(mockCurrentSpeech?.options.language).toBe("en-GB");
    await finishPassage();
    await answer([{ index: 0, offset: 0, text: long("Longue") }], "en-GB");
    expect(mockCurrentSpeech?.options.language).toBe("fr");
  });

  it("keeps the declared region when the text is in the same language", async () => {
    jest.mocked(detectLanguage).mockResolvedValue("en");
    const { answer } = await setup();
    await answer([{ index: 0, offset: 0, text: long("Text") }], "en-GB");
    expect(mockCurrentSpeech?.options.language).toBe("en-GB");
  });

  it.each([
    ["the reader reports an error", { type: "epubText", payload: { requestId: "1", section: 2, error: true } }],
    ["the reader never answers", null],
  ])("shows a problem when %s", async (_name, message) => {
    const { result, receive } = await setup();
    if (message) await receive(message);
    else await advance(15_000);
    expect(result.current).toMatchObject({ status: "idle", problem: "failed" });
  });

  it("stops when the reader closes, and ignores a late answer", async () => {
    const { result, receive, answer } = await setup();
    await receive({ type: "epubReaderState", payload: null });
    expect(result.current).toMatchObject({ isReaderOpen: false, status: "idle", problem: null });
    await answer([{ index: 0, offset: 0, text: "Late." }]);
    await advance(15_000);
    expect(Speech.speak).not.toHaveBeenCalled();
    expect(result.current.problem).toBeNull();
  });

  it("leaves other messages to the screen", async () => {
    const { result } = await setup();
    expect(result.current.handleMessage({ type: "click", payload: {} })).toBe(false);
    expect(result.current.handleMessage({ type: "epubReaderMoved" })).toBe(true);
  });
});
