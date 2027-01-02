/* eslint-disable import/first -- jest.mock must precede imports */
import { fireEvent, render, screen } from "@testing-library/react-native";

const mockUseInstallment = jest.fn();
const mockUsePurchase = jest.fn();
const mockMiniAudioPlayer = jest.fn();

jest.mock("react-native-webview", () => {
  const React = require("react");
  const { View } = require("react-native");
  return {
    WebView: React.forwardRef(function MockWebView(props: Record<string, unknown>, ref: unknown) {
      React.useImperativeHandle(ref, () => ({ postMessage: jest.fn() }));
      return React.createElement(View, { testID: "post-webview", ...props });
    }),
  };
});

jest.mock("@/components/library/use-purchases", () => ({
  useInstallment: () => mockUseInstallment(),
  usePurchase: () => mockUsePurchase(),
  fetchPurchaseDetail: jest.fn(),
}));

jest.mock("@/components/use-audio-player-sync", () => ({
  useAudioPlayerSync: () => ({
    playAudio: jest.fn(),
    pauseAudio: jest.fn(),
    activeResourceId: null,
    isPlaying: false,
  }),
}));

jest.mock("@/components/mini-audio-player", () => ({
  MiniAudioPlayer: (props: { bottomInset?: number }) => {
    mockMiniAudioPlayer(props);
    return null;
  },
}));

jest.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 34, left: 0 }),
}));

jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ accessToken: "test-token" }) }));

jest.mock("expo-router", () => ({
  Stack: { Screen: () => null },
  useLocalSearchParams: () => ({ id: "post-1", purchaseId: "purchase-1" }),
  useRouter: () => ({ push: jest.fn() }),
}));

jest.mock("expo-file-system", () => ({
  File: { downloadFileAsync: jest.fn() },
  Paths: { cache: "/cache" },
}));

jest.mock("uniwind", () => ({
  ...jest.requireActual("uniwind"),
  useCSSVariable: () => ["#000000", "#ffffff", "Mabry Pro"],
}));

import PostScreen from "@/app/post/[id]";
import { RequestError } from "@/lib/request";

describe("PostScreen", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUseInstallment.mockReturnValue({
      data: {
        name: "Lesson 1",
        message: "<p>Watch this</p>",
        published_at: "2026-07-01T00:00:00Z",
        creator_name: "Seller",
        url_redirect_external_id: "redirect-1",
        files_data: [],
      },
      error: null,
      refetch: jest.fn(),
    });
    mockUsePurchase.mockReturnValue({
      purchase_id: "purchase-1",
      url_redirect_token: "token-1",
    });
  });

  it("lets video in a post body play inline and go fullscreen", () => {
    render(<PostScreen />);

    const webView = screen.getByTestId("post-webview");
    expect(webView.props.allowsInlineMediaPlayback).toBe(true);
    expect(webView.props.allowsFullscreenVideo).toBe(true);
  });

  it("keeps the audio player clear of the system gesture area", () => {
    render(<PostScreen />);

    expect(mockMiniAudioPlayer).toHaveBeenLastCalledWith({ bottomInset: 34 });
  });

  it("says that the post isn't available when the server can't find it for this person", () => {
    mockUseInstallment.mockReturnValue({
      data: undefined,
      error: new RequestError(404, "Request failed: 404 Not found"),
      refetch: jest.fn(),
    });

    render(<PostScreen />);

    expect(screen.getByText("This post isn't available")).toBeOnTheScreen();
    expect(screen.queryByText("Try again")).not.toBeOnTheScreen();
  });

  it("offers another try when the post didn't load", () => {
    const refetch = jest.fn();
    mockUseInstallment.mockReturnValue({
      data: undefined,
      error: new TypeError("Network request failed"),
      refetch,
    });

    render(<PostScreen />);
    fireEvent.press(screen.getByText("Try again"));

    expect(screen.getByText("This post didn't load")).toBeOnTheScreen();
    expect(refetch).toHaveBeenCalledTimes(1);
  });

  it("keeps showing a post it already has when a later request fails", () => {
    mockUseInstallment.mockReturnValue({
      ...mockUseInstallment(),
      error: new RequestError(404, "Request failed: 404 Not found"),
    });

    render(<PostScreen />);

    expect(screen.getByText("Lesson 1")).toBeOnTheScreen();
  });
});
