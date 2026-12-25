import { useReadAloud } from "@/components/use-read-aloud";
import { addSpeechAudioLostListener, endSpeechAudio, extractPageText, startSpeechAudio } from "@/modules/pdf-text";
import { act, renderHook } from "@testing-library/react-native";
import * as SecureStore from "expo-secure-store";
import * as Speech from "expo-speech";
import { AppState, Platform } from "react-native";
import TrackPlayer from "react-native-track-player";

type SpeechCallbacks = {
  language?: string;
  rate?: number;
  onStart: () => void;
  onBoundary: (event: { charIndex: number }) => void;
  onDone: () => void;
  onError: (e: Error) => void;
};

let mockPages: string[] = [];
let mockCurrentSpeech: { text: string; options: SpeechCallbacks & { onStopped: () => void } } | null = null;

jest.mock("@/modules/pdf-text", () => ({
  extractPageText: jest.fn(async (_uri: string, page: number) => ({ text: mockPages[page], language: "en" })),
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

const flush = () => act(async () => void (await jest.advanceTimersByTimeAsync(0)));
const settlePageTurn = () => act(async () => void (await jest.advanceTimersByTimeAsync(500)));
const finishPassage = async () => {
  await act(async () => {
    const finished = mockCurrentSpeech;
    mockCurrentSpeech = null;
    finished!.options.onDone();
    await jest.advanceTimersByTimeAsync(0);
  });
};
const holdNextStart = () => {
  let start = () => {};
  jest.mocked(Speech.speak).mockImplementationOnce((text, options) => {
    mockCurrentSpeech = { text, options: options as never };
    start = () => (options as SpeechCallbacks).onStart();
  });
  return () => act(async () => start());
};
const long = (name: string) => `${name} ${"word ".repeat(40)}ends here.`;

const setup = ({ followsPageTurns = true, currentPage = 1 } = {}) => {
  const onPageChange = jest.fn();
  const props = (page: number, uri: string | null = "file:///book.pdf") => ({
    uri,
    currentPage: page,
    totalPages: mockPages.length,
    followsPageTurns,
    onPageChange,
  });
  const hook = renderHook(useReadAloud, { initialProps: props(currentPage) });
  return {
    ...hook,
    onPageChange,
    showPage: (page: number) => hook.rerender(props(page)),
    changeFile: (uri: string | null) => hook.rerender(props(currentPage, uri)),
    turnPagesOneAtATime: (page: number) => hook.rerender({ ...props(page), followsPageTurns: true }),
  };
};

describe("useReadAloud", () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.clearAllMocks();
    mockCurrentSpeech = null;
    mockPages = ["Page one.", "Page two.", "Page three."];
  });
  afterEach(() => jest.useRealTimers());

  it("reads the visible page in its language, after pausing other audio", async () => {
    const { result } = setup({ currentPage: 2 });
    act(() => result.current.play());
    await flush();

    expect(TrackPlayer.pause).toHaveBeenCalled();
    expect(startSpeechAudio).toHaveBeenCalled();
    expect(mockCurrentSpeech).toMatchObject({ text: "Page two.", options: { language: "en" } });
    expect(result.current).toMatchObject({ status: "playing", readingPage: 2 });
  });

  it("turns the page at its end, and stops after the last one", async () => {
    const { result, onPageChange, showPage } = setup({ currentPage: 2 });
    act(() => result.current.play());
    await flush();
    await finishPassage();

    expect(onPageChange).toHaveBeenCalledWith(3);
    showPage(3);
    await settlePageTurn();
    expect(mockCurrentSpeech?.text).toBe("Page three.");
    expect(Speech.speak).toHaveBeenCalledTimes(2);

    await finishPassage();
    expect(result.current).toMatchObject({ status: "idle", readingPage: null, problem: null });
    expect(endSpeechAudio).toHaveBeenCalled();
  });

  it("resumes at the passage where it was paused", async () => {
    mockPages = [`${long("First")} ${long("Second")}`];
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    await finishPassage();
    expect(mockCurrentSpeech?.text).toMatch(/^Second/);

    act(() => result.current.pause());
    await flush();
    expect(mockCurrentSpeech).toBeNull();
    expect(result.current.status).toBe("paused");

    act(() => result.current.play());
    await flush();
    expect(mockCurrentSpeech?.text).toMatch(/^Second/);
  });

  it("resumes at the word where it was paused", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => mockCurrentSpeech!.options.onBoundary({ charIndex: 5 }));
    act(() => result.current.pause());
    await flush();

    act(() => result.current.play());
    await flush();
    expect(mockCurrentSpeech?.text).toBe("one.");
  });

  it("changes the speed from the current word, and keeps it for the next page", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    expect(mockCurrentSpeech?.options.rate).toBeUndefined();

    act(() => mockCurrentSpeech!.options.onBoundary({ charIndex: 5 }));
    act(() => result.current.changeSpeed());
    await flush();
    expect(result.current).toMatchObject({ status: "playing", speed: 1.25, readingPage: 1 });
    expect(mockCurrentSpeech?.text).toBe("one.");
    const faster = mockCurrentSpeech!.options.rate!;
    expect(faster).toBeGreaterThan(1);
    expect(SecureStore.setItemAsync).toHaveBeenCalledWith("read_aloud_speed", "1.25");

    await finishPassage();
    expect(mockCurrentSpeech).toMatchObject({ text: "Page two.", options: { rate: faster } });
  });

  it("stays on the passage when iOS reports the stop as a normal end", async () => {
    mockPages = [`${long("First")} ${long("Second")}`];
    jest
      .mocked(Speech.stop)
      .mockImplementationOnce(async () => {})
      .mockImplementationOnce(async () => {
        const stopped = mockCurrentSpeech;
        mockCurrentSpeech = null;
        stopped?.options.onDone();
      });
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => mockCurrentSpeech!.options.onBoundary({ charIndex: 6 }));
    act(() => result.current.changeSpeed());
    await flush();
    expect(mockCurrentSpeech?.text).toMatch(/^word .*ends here\.$/);
  });

  it("uses the last of several quick speed changes, even before speech starts", async () => {
    const start = holdNextStart();
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => result.current.changeSpeed());
    act(() => result.current.changeSpeed());
    await start();
    await flush();
    expect(result.current).toMatchObject({ status: "playing", speed: 1.5 });
    expect(mockCurrentSpeech?.text).toBe("Page one.");
    expect(jest.mocked(Speech.speak).mock.calls.at(-1)![1]!.rate).toBeGreaterThan(1.1);
  });

  it("does not stop restarted speech that has not started yet", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    const start = holdNextStart();
    act(() => result.current.changeSpeed());
    await flush();

    jest.mocked(Speech.stop).mockClear();
    act(() => result.current.changeSpeed());
    expect(Speech.stop).not.toHaveBeenCalled();

    await start();
    await flush();
    expect(Speech.stop).toHaveBeenCalledTimes(1);
    expect(result.current).toMatchObject({ status: "playing", speed: 1.5 });
    expect(mockCurrentSpeech?.text).toBe("Page one.");
  });

  it("changes the speed while paused without starting speech", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => result.current.pause());
    await flush();
    act(() => result.current.changeSpeed());
    await flush();
    expect(result.current).toMatchObject({ status: "paused", speed: 1.25 });
    expect(mockCurrentSpeech).toBeNull();
  });

  it("starts with the speed the reader chose last", async () => {
    jest.mocked(SecureStore.getItemAsync).mockResolvedValueOnce("2");
    const { result } = setup();
    await flush();
    expect(result.current.speed).toBe(2);
  });

  it("follows the reader to another page when pages turn one at a time", async () => {
    const { result, showPage } = setup();
    act(() => result.current.play());
    await flush();
    showPage(3);
    await settlePageTurn();
    expect(mockCurrentSpeech?.text).toBe("Page three.");
    expect(result.current.readingPage).toBe(3);
  });

  it("keeps its place while the reader scrolls elsewhere, and does not pull them back", async () => {
    const { result, showPage, onPageChange } = setup({ followsPageTurns: false });
    act(() => result.current.play());
    await flush();
    showPage(3);
    await settlePageTurn();
    expect(mockCurrentSpeech?.text).toBe("Page one.");

    await finishPassage();
    expect(mockCurrentSpeech?.text).toBe("Page two.");
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it.each([100, 1_000])("reads the page the reader turned to while the first one took %i ms to load", async (delay) => {
    jest
      .mocked(extractPageText)
      .mockImplementationOnce(
        () => new Promise((resolve) => setTimeout(() => resolve({ text: "Page one.", language: "en" }), delay)),
      );
    const { result, onPageChange, showPage } = setup();
    act(() => result.current.play());
    await flush();
    showPage(3);
    await act(async () => void (await jest.advanceTimersByTimeAsync(2_000)));

    expect(Speech.speak).toHaveBeenCalledTimes(1);
    expect(mockCurrentSpeech?.text).toBe("Page three.");
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it("reads the visible page after a switch to single pages", async () => {
    const { result, showPage, turnPagesOneAtATime, onPageChange } = setup({ followsPageTurns: false });
    act(() => result.current.play());
    await flush();
    showPage(3);
    turnPagesOneAtATime(3);
    await settlePageTurn();

    expect(mockCurrentSpeech?.text).toBe("Page three.");
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it("resumes without pulling the reader back when they scrolled away while paused", async () => {
    const { result, showPage, onPageChange } = setup({ followsPageTurns: false });
    act(() => result.current.play());
    await flush();
    act(() => result.current.pause());
    showPage(3);
    act(() => result.current.play());
    await flush();

    expect(mockCurrentSpeech?.text).toBe("Page one.");
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it.each(["playing", "paused"])("forgets its place when the file changes while %s", async (status) => {
    const { result, changeFile } = setup();
    act(() => result.current.play());
    await flush();
    if (status === "paused") act(() => result.current.pause());
    changeFile(null);
    await flush();
    expect(result.current).toMatchObject({ status: "idle", readingPage: null });

    mockPages = ["Another book."];
    changeFile("file:///other.pdf");
    act(() => result.current.play());
    await flush();
    expect(mockCurrentSpeech?.text).toBe("Another book.");
  });

  it("skips pages without text", async () => {
    mockPages = ["", " ", "Chapter one."];
    const { result, onPageChange } = setup();
    act(() => result.current.play());
    await flush();
    expect(mockCurrentSpeech?.text).toBe("Chapter one.");
    expect(onPageChange).toHaveBeenCalledWith(3);
  });

  it("says when there is no text to read", async () => {
    mockPages = ["", ""];
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    expect(result.current).toMatchObject({ status: "idle", problem: "no-text" });
    expect(Speech.speak).not.toHaveBeenCalled();
    expect(TrackPlayer.pause).not.toHaveBeenCalled();

    act(() => result.current.dismissProblem());
    expect(result.current.problem).toBeNull();
  });

  it("reports a speech or extraction failure", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    await act(async () => mockCurrentSpeech!.options.onError(new Error("engine")));
    expect(result.current).toMatchObject({ status: "idle", problem: "failed" });

    jest.mocked(extractPageText).mockRejectedValueOnce(new Error("bad file"));
    act(() => result.current.play());
    await flush();
    expect(result.current).toMatchObject({ status: "idle", problem: "failed" });
  });

  it("reports a failure when speech never starts", async () => {
    jest.mocked(Speech.speak).mockImplementationOnce(() => {});
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    expect(result.current.status).toBe("loading");

    await act(async () => void (await jest.advanceTimersByTimeAsync(30_000)));
    expect(result.current).toMatchObject({ status: "idle", problem: "failed" });
    expect(Speech.stop).toHaveBeenCalled();
  });

  it("keeps reading a passage that takes longer than the start limit", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    await act(async () => void (await jest.advanceTimersByTimeAsync(60_000)));
    expect(result.current).toMatchObject({ status: "playing", problem: null });
  });

  it("does not start speaking when stopped while the page text loads", async () => {
    let finishExtraction!: (page: { text: string; language: string }) => void;
    jest.mocked(extractPageText).mockReturnValueOnce(new Promise((resolve) => (finishExtraction = resolve)));
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => result.current.stop());
    await act(async () => finishExtraction({ text: "Too late.", language: "en" }));
    expect(startSpeechAudio).not.toHaveBeenCalled();
    expect(Speech.speak).not.toHaveBeenCalled();
    expect(result.current.status).toBe("idle");
  });

  it("silences speech when the reader closes, and leaves other audio alone when nothing was read", async () => {
    setup().unmount();
    await flush();
    expect(endSpeechAudio).not.toHaveBeenCalled();

    const { result, unmount } = setup();
    act(() => result.current.play());
    await flush();
    unmount();
    await flush();
    expect(mockCurrentSpeech).toBeNull();
    expect(endSpeechAudio).toHaveBeenCalledTimes(1);
  });

  it("pauses when a call or another app takes the audio", async () => {
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => jest.mocked(addSpeechAudioLostListener).mock.calls.at(-1)![0]());
    await flush();
    expect(result.current.status).toBe("paused");
    expect(mockCurrentSpeech).toBeNull();
  });

  it.each([
    { os: "ios" as const, endsSession: 0 },
    { os: "android" as const, endsSession: 1 },
  ])("hands the audio to the audiobook when it starts playing on $os", async ({ os, endsSession }) => {
    const platform = jest.replaceProperty(Platform, "OS", os);
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    const onPlayWhenReady = jest.mocked(TrackPlayer.addEventListener).mock.calls.at(-1)![1] as (event: {
      playWhenReady: boolean;
    }) => void;
    act(() => onPlayWhenReady({ playWhenReady: false }));
    expect(result.current.status).toBe("playing");

    jest.mocked(endSpeechAudio).mockClear();
    act(() => onPlayWhenReady({ playWhenReady: true }));
    await flush();
    act(() => result.current.stop());
    await flush();
    expect(mockCurrentSpeech).toBeNull();
    expect(endSpeechAudio).toHaveBeenCalledTimes(endsSession);
    platform.restore();
  });

  it("keeps the page the reader turned to just before the read page ended", async () => {
    const { result, showPage, onPageChange } = setup({ currentPage: 2 });
    act(() => result.current.play());
    await flush();
    showPage(1);
    await finishPassage();
    expect(onPageChange).not.toHaveBeenCalled();

    await settlePageTurn();
    expect(mockCurrentSpeech?.text).toBe("Page one.");
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it("pauses on Android when the app goes to the background", async () => {
    const platform = jest.replaceProperty(Platform, "OS", "android");
    const listen = jest.spyOn(AppState, "addEventListener");
    const { result } = setup();
    act(() => result.current.play());
    await flush();
    act(() => listen.mock.calls.at(-1)![1]("background"));
    await flush();
    expect(result.current.status).toBe("paused");
    platform.restore();
    listen.mockRestore();
  });
});
