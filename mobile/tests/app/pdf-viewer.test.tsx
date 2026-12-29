import { fireEvent, screen, waitFor } from "@testing-library/react-native";
import { renderWithQueryClient } from "../render-with-query-client";

type MockSearchParams = {
  uri: string;
  title?: string;
  fileName?: string;
  productFileId?: string;
};

const defaultSearchParams: MockSearchParams = {
  uri: "https://example.com/test.pdf",
  title: "Test PDF",
  fileName: "HOW TO BECOME AN ELITE PLAYER AND BE BETTER THAN 99%.pdf",
  productFileId: "pf1",
};
let mockSearchParams: MockSearchParams = { ...defaultSearchParams };

jest.mock("expo-router", () => {
  const { Pressable, Text } = jest.requireActual("react-native");
  const Children = ({ children }: { children?: React.ReactNode }) => children;
  const Button = (props: { accessibilityLabel: string; disabled?: boolean; onPress: () => void }) => (
    <Pressable accessibilityRole="button" {...props} />
  );
  const MenuAction = ({ children, isOn, onPress }: { children: string; isOn?: boolean; onPress: () => void }) => (
    <Pressable accessibilityRole="button" accessibilityState={{ selected: isOn }} onPress={onPress}>
      <Text>{children}</Text>
    </Pressable>
  );
  return {
    useLocalSearchParams: () => mockSearchParams,
    Stack: { Screen: () => null, Toolbar: Object.assign(Children, { Button, Menu: Children, MenuAction }) },
  };
});

jest.mock("expo-sharing", () => ({
  isAvailableAsync: jest.fn(),
  shareAsync: jest.fn(),
}));

jest.mock("expo-file-system", () => {
  const Paths = { cache: "/cache" };
  class Directory {
    uri: string;
    exists = true;
    constructor(parent: string | { uri: string }, name: string) {
      const base = typeof parent === "string" ? parent : parent.uri;
      this.uri = `${base}/${name}`;
    }
    create() {}
  }
  class File {
    name: string;
    uri: string;
    static downloadFileAsync = jest.fn().mockResolvedValue({ uri: "file:///cache/test.pdf" });
    constructor(parent: string | { uri: string }, name?: string) {
      const base = typeof parent === "string" ? parent : parent.uri;
      this.name = name ?? "";
      this.uri = name === undefined ? base : `${base}/${name}`;
    }
  }
  return { Directory, File, Paths };
});

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({ accessToken: "test-token" }),
}));

jest.mock("@/lib/media-location", () => ({
  updateMediaLocation: jest.fn(),
}));

jest.mock("@/modules/pdf-thumbnail", () => ({
  generateThumbnail: jest.fn().mockResolvedValue({ uri: "file:///thumb.jpg", width: 300, height: 420 }),
}));

jest.mock("@/components/pdf-navigation-sheet", () => ({
  PdfNavigationSheet: () => null,
}));

jest.mock("@/modules/pdf-text", () => ({
  extractPageText: jest.fn(async (_uri: string, page: number) => ({
    text: `Text of page ${page + 1}.`,
    language: "en",
  })),
  startSpeechAudio: jest.fn(async () => {}),
  endSpeechAudio: jest.fn(async () => {}),
  addSpeechAudioLostListener: jest.fn(() => ({ remove: jest.fn() })),
}));

jest.mock("expo-speech", () => ({
  speak: jest.fn((_text: string, options: { onStart: () => void }) => options.onStart()),
  stop: jest.fn(async () => {}),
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

let mockOnError: ((e: unknown) => void) | null = null;
let mockPdfProps: Record<string, any> = {};
const mockPdfMount = jest.fn();
const mockPdfUnmount = jest.fn();

type Deferred<T> = {
  promise: Promise<T>;
  resolve: (value: T) => void;
  reject: (error: Error) => void;
};

const deferred = <T,>(): Deferred<T> => {
  let resolve!: (value: T) => void;
  let reject!: (error: Error) => void;
  const promise = new Promise<T>((promiseResolve, promiseReject) => {
    resolve = promiseResolve;
    reject = promiseReject;
  });

  return { promise, resolve, reject };
};

jest.mock("react-native-pdf", () => {
  const { forwardRef, useEffect } = require("react");
  const { View } = require("react-native");
  return {
    __esModule: true,
    default: forwardRef((props: Record<string, unknown>, _ref: unknown) => {
      mockOnError = props.onError as any;
      mockPdfProps = props;
      useEffect(() => {
        mockPdfMount();
        return () => mockPdfUnmount();
      }, []);
      return <View testID="pdf-component" accessibilityLabel={props.horizontal ? "single" : "continuous"} />;
    }),
  };
});

import PdfViewerScreen from "@/app/pdf-viewer";
import { act } from "react";

const renderWithProviders = () => renderWithQueryClient(<PdfViewerScreen />);

describe("PdfViewerScreen", () => {
  // The first test in this suite pays the cold-render cost of the whole PDF screen.
  // On a loaded CI runner that can exceed jest's default 5s test budget, which made
  // this file the repo's recurring flake (fails on busy runs, passes on reruns with
  // no code change). Give the suite a budget that absorbs a slow cold start.
  jest.setTimeout(20000);

  beforeEach(() => {
    const { File } = require("expo-file-system");
    const Sharing = require("expo-sharing");
    mockSearchParams = { ...defaultSearchParams };
    mockOnError = null;
    mockPdfMount.mockClear();
    mockPdfUnmount.mockClear();
    File.downloadFileAsync.mockReset();
    File.downloadFileAsync.mockResolvedValue({ uri: "file:///cache/test.pdf" });
    Sharing.isAvailableAsync.mockReset();
    Sharing.shareAsync.mockReset();
    Sharing.isAvailableAsync.mockResolvedValue(true);
  });

  it("remounts once immediately when changing view mode and keeps the selected mode mounted", async () => {
    renderWithProviders();
    await act(async () => {});
    expect(mockPdfMount).toHaveBeenCalledTimes(1);

    expect(screen.getByRole("button", { name: "Single page" })).toBeSelected();

    fireEvent.press(screen.getByText("Continuous"));

    expect(screen.getByTestId("pdf-component").props.accessibilityLabel).toBe("continuous");
    expect(screen.getByRole("button", { name: "Continuous" })).toBeSelected();
    expect(screen.getByRole("button", { name: "Single page" })).not.toBeSelected();
    expect(mockPdfMount).toHaveBeenCalledTimes(2);
    expect(mockPdfUnmount).toHaveBeenCalledTimes(1);

    fireEvent.press(screen.getByText("Continuous"));

    expect(screen.getByTestId("pdf-component")).toBeTruthy();
    expect(mockPdfMount).toHaveBeenCalledTimes(2);
    expect(mockPdfUnmount).toHaveBeenCalledTimes(1);

    fireEvent.press(screen.getByText("Single page"));

    expect(screen.getByTestId("pdf-component").props.accessibilityLabel).toBe("single");
    expect(mockPdfMount).toHaveBeenCalledTimes(3);
    expect(mockPdfUnmount).toHaveBeenCalledTimes(2);
  });

  it("reads the open page aloud and stops", async () => {
    const Speech = require("expo-speech");
    renderWithProviders();
    await act(async () => {});
    expect(screen.queryByLabelText("Read aloud")).toBeNull();

    act(() => {
      mockPdfProps.onLoadComplete(5, "", {}, []);
      mockPdfProps.onPageChanged(3);
    });
    fireEvent.press(screen.getByLabelText("Read aloud"));
    await act(async () => {});

    expect(Speech.speak).toHaveBeenCalledWith("Text of page 3.", expect.objectContaining({ language: "en" }));
    expect(screen.getByLabelText("Pause reading")).toBeTruthy();
    fireEvent.press(screen.getByLabelText("Reading speed"));
    expect(screen.getByLabelText("Reading speed")).toHaveTextContent("1.25x");

    fireEvent.press(screen.getByLabelText("Stop reading"));
    await act(async () => {});
    expect(screen.getByLabelText("Read aloud")).toBeTruthy();
  });

  it("stays on the current page when the view mode changes", async () => {
    renderWithProviders();
    await act(async () => {});
    act(() => {
      mockPdfProps.onLoadComplete(5, "", {}, []);
      mockPdfProps.onPageChanged(4);
    });
    fireEvent.press(screen.getByText("Continuous"));
    expect(mockPdfProps.page).toBe(4);
  });

  it("shows error view with Try again button when PDF fails to load", async () => {
    renderWithProviders();

    // Flushing microtasks is deterministic; polling with waitFor times out on slow CI runners.
    await act(async () => {});
    expect(screen.getByTestId("pdf-component")).toBeTruthy();
    expect(screen.queryByText("Try again")).toBeNull();

    act(() => {
      mockOnError!(new Error("open failed: ENOENT (No such file or directory)"));
    });

    expect(screen.getByText("Try again")).toBeTruthy();
    expect(screen.getByText(/Unable to load this PDF/)).toBeTruthy();
    expect(screen.queryByTestId("pdf-component")).toBeNull();
  });

  it("re-mounts PDF component when Try again is pressed", async () => {
    renderWithProviders();

    await act(async () => {});
    expect(screen.getByTestId("pdf-component")).toBeTruthy();

    act(() => {
      mockOnError!(new Error("ENOENT"));
    });

    fireEvent.press(screen.getByText("Try again"));

    await act(async () => {});
    expect(screen.getByTestId("pdf-component")).toBeTruthy();
    expect(screen.queryByText("Try again")).toBeNull();
  });

  it("shows loading spinner while downloading PDF", () => {
    const { File } = require("expo-file-system");
    File.downloadFileAsync.mockReturnValueOnce(new Promise(() => {}));

    renderWithProviders();

    expect(screen.getByTestId("loading-spinner")).toBeTruthy();
    expect(screen.queryByTestId("pdf-component")).toBeNull();
  });

  it("shows error view when PDF download fails", async () => {
    const { File } = require("expo-file-system");
    File.downloadFileAsync
      .mockRejectedValueOnce(new Error("Network error"))
      .mockRejectedValueOnce(new Error("Network error"));

    renderWithProviders();

    await waitFor(() => expect(screen.getByText("Try again")).toBeTruthy());
    expect(screen.getByText(/Unable to load this PDF/)).toBeTruthy();
    expect(screen.queryByTestId("pdf-component")).toBeNull();
  });

  it("says the PDF is not available in the app when the download still 404s after a retry", async () => {
    const { File } = require("expo-file-system");
    File.downloadFileAsync
      .mockRejectedValueOnce(new Error("response has status: 404"))
      .mockRejectedValueOnce(new Error("response has status: 404"));

    renderWithProviders();

    await waitFor(() => expect(screen.getByText(/isn't available in the app/)).toBeTruthy());
    expect(screen.queryByText("Try again")).toBeNull();
    expect(screen.queryByText(/temporarily unavailable/)).toBeNull();
  });

  it("ignores stale retry failures after a newer retry succeeds", async () => {
    const { File } = require("expo-file-system");
    const slowFailure = deferred<{ uri: string }>();
    const fastSuccess = deferred<{ uri: string }>();
    File.downloadFileAsync
      .mockRejectedValueOnce(new Error("response has status: 403"))
      .mockReturnValueOnce(slowFailure.promise)
      .mockReturnValueOnce(fastSuccess.promise);

    renderWithProviders();

    await waitFor(() => expect(screen.getByText("Try again")).toBeTruthy());
    const retryButton = screen.getByText("Try again");

    act(() => {
      fireEvent.press(retryButton);
      fireEvent.press(retryButton);
    });

    expect(File.downloadFileAsync).toHaveBeenCalledTimes(3);

    await act(async () => {
      fastSuccess.resolve({ uri: "file:///cache/fast.pdf" });
    });

    await waitFor(() => expect(screen.getByTestId("pdf-component")).toBeTruthy());

    await act(async () => {
      slowFailure.reject(new Error("Stale retry failure"));
    });

    expect(screen.queryByText(/Unable to load this PDF/)).toBeNull();
    expect(screen.getByTestId("pdf-component")).toBeTruthy();
  });

  it("downloads to a sanitized cache destination so PDFs with special characters in the name load", async () => {
    const { File } = require("expo-file-system");

    renderWithProviders();

    await waitFor(() => expect(screen.getByTestId("pdf-component")).toBeTruthy());

    const destination = File.downloadFileAsync.mock.calls[0][1];
    expect(destination.uri).toBe("/cache/pf1/HOW TO BECOME AN ELITE PLAYER AND BE BETTER THAN 99_.pdf");
    expect(destination.uri).not.toContain("%");
  });

  it("downloads to a sanitized fallback cache destination when product file id is missing", async () => {
    const { File } = require("expo-file-system");
    mockSearchParams = {
      uri: "https://example.com/test.pdf",
      title: "Test PDF",
      fileName: "100% bonus #1.pdf",
    };

    renderWithProviders();

    await waitFor(() => expect(screen.getByTestId("pdf-component")).toBeTruthy());

    const destination = File.downloadFileAsync.mock.calls[0][1];
    expect(destination.uri).toBe("/cache/pdf-viewer/100_ bonus _1.pdf");
    expect(destination.uri).not.toContain("%");
    expect(destination.uri).not.toContain("#");
  });

  it("shares the cached PDF file when available", async () => {
    const { File } = require("expo-file-system");
    const Sharing = require("expo-sharing");

    renderWithProviders();

    await waitFor(() => expect(screen.getByTestId("pdf-component")).toBeTruthy());

    fireEvent.press(screen.getByLabelText("Share PDF"));

    await waitFor(() => expect(Sharing.shareAsync).toHaveBeenCalledWith("file:///cache/test.pdf"));
    expect(File.downloadFileAsync).toHaveBeenCalledTimes(1);
  });
});
