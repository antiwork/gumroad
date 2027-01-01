import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import { Alert as NativeAlert, StyleSheet } from "react-native";

const mockUseAuth = jest.fn();
const mockSafeOpenURL = jest.fn();
const mockFileConstructor = jest.fn();
const mockDownloadFileAsync = jest.fn();
const mockOpen = jest.fn();
const mockReadBytes = jest.fn();
const mockClose = jest.fn();
const mockDelete = jest.fn();
const mockIsSharingAvailableAsync = jest.fn();
const mockShareAsync = jest.fn();
const mockCaptureException = jest.fn();

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => mockUseAuth(),
}));

jest.mock("@/lib/open-url", () => ({
  safeOpenURL: (url: string) => mockSafeOpenURL(url),
}));

jest.mock("expo-router", () => ({
  Stack: {
    Screen: ({ options }: { options?: { headerRight?: () => React.ReactNode } }) => {
      const React = require("react");
      return React.createElement(React.Fragment, null, options?.headerRight?.());
    },
  },
}));

jest.mock("expo-file-system", () => {
  const File = jest.fn((...args: unknown[]) => mockFileConstructor(...args));
  (File as unknown as { downloadFileAsync: unknown }).downloadFileAsync = (...args: unknown[]) =>
    mockDownloadFileAsync(...args);
  return { File, Paths: { cache: "/cache" } };
});

jest.mock("expo-sharing", () => ({
  isAvailableAsync: () => mockIsSharingAvailableAsync(),
  shareAsync: (...args: unknown[]) => mockShareAsync(...args),
}));

jest.mock("@sentry/react-native", () => ({
  captureException: (...args: unknown[]) => mockCaptureException(...args),
}));

jest.mock("react-native-webview", () => {
  const React = require("react");
  const { View } = require("react-native");
  return {
    WebView: (props: Record<string, unknown>) =>
      React.createElement(View, { testID: "sales-export-webview", ...props }),
  };
});

jest.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 34, left: 0 }),
}));

import SalesExportScreen from "@/app/sales-export";

describe("SalesExportScreen", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUseAuth.mockReturnValue({ isLoading: false, accessToken: "test-access-token" });
    mockFileConstructor.mockReturnValue({
      uri: "file:///cache/sales.csv",
      open: mockOpen,
      delete: mockDelete,
    });
    mockOpen.mockReturnValue({ readBytes: mockReadBytes, close: mockClose });
    mockReadBytes.mockResolvedValue(new Uint8Array([80]));
    mockDownloadFileAsync.mockResolvedValue({ uri: "file:///cache/sales.csv" });
    mockIsSharingAvailableAsync.mockResolvedValue(true);
  });

  it("explains the CSV and shows the web view only for a page of gumroad.com", () => {
    render(<SalesExportScreen />);

    const webView = () => screen.getByTestId("sales-export-webview", { includeHiddenElements: true });
    expect(screen.getByText("All your sales in one file")).toBeTruthy();
    expect(StyleSheet.flatten(webView().props.containerStyle)).toEqual({ opacity: 0 });

    fireEvent(webView(), "message", { nativeEvent: { data: "page" } });

    expect(screen.queryByText("All your sales in one file")).toBeNull();
    expect(StyleSheet.flatten(webView().props.containerStyle)).not.toEqual({ opacity: 0 });
  });

  it("loads the authenticated export page inside the WebView", () => {
    render(<SalesExportScreen />);

    expect(screen.getByTestId("sales-export-webview").props.source).toEqual({
      uri: "https://example.com/purchases/export?access_token=test-access-token&mobile_token=test-mobile-token",
    });
    expect(screen.getByTestId("sales-export-webview").props.incognito).toBe(true);
    expect(screen.getByTestId("sales-export-webview").props.sharedCookiesEnabled).toBeUndefined();
  });

  it("keeps Gumroad navigation in the WebView and opens external links outside it", () => {
    render(<SalesExportScreen />);

    const shouldStart = screen.getByTestId("sales-export-webview").props.onShouldStartLoadWithRequest as (request: {
      url: string;
      mainDocumentURL?: string;
    }) => boolean;

    expect(shouldStart({ url: "https://example.com/settings" })).toBe(true);
    expect(shouldStart({ url: "about:blank" })).toBe(true);
    expect(
      shouldStart({
        url: "https://cdn.example.test/embed",
        mainDocumentURL:
          "https://example.com/purchases/export?access_token=test-access-token&mobile_token=test-mobile-token",
      }),
    ).toBe(true);

    expect(shouldStart({ url: "https://external.example/test" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://external.example/test");

    mockSafeOpenURL.mockClear();
    expect(shouldStart({ url: "mailto:support@example.com" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("mailto:support@example.com");
  });

  it("keeps the download button clear of the system gesture area", () => {
    render(<SalesExportScreen />);

    let container = screen.getByText("Download CSV").parent;
    while (container && !container.props.style?.paddingBottom) container = container.parent;

    expect(container?.props.style.paddingBottom).toBeGreaterThan(34);
  });

  it("downloads the sales export and opens the native share sheet", async () => {
    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(mockShareAsync).toHaveBeenCalledWith("file:///cache/sales.csv", {
        UTI: "public.comma-separated-values-text",
        mimeType: "text/csv",
        dialogTitle: "Export all sales",
      });
    });
    expect(mockFileConstructor).toHaveBeenCalledWith("/cache", "sales.csv");
    expect(mockDownloadFileAsync).toHaveBeenCalledWith(
      "https://example.com/purchases/export?access_token=test-access-token&mobile_token=test-mobile-token",
      expect.objectContaining({ uri: "file:///cache/sales.csv" }),
      { idempotent: true },
    );
    expect(mockDelete).not.toHaveBeenCalled();
  });

  it("closes the file handle only after the first-byte read resolves", async () => {
    let resolveRead: (bytes: Uint8Array) => void = () => {};
    mockReadBytes.mockReturnValueOnce(
      new Promise<Uint8Array>((resolve) => {
        resolveRead = resolve;
      }),
    );

    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(mockReadBytes).toHaveBeenCalled();
    });
    expect(mockClose).not.toHaveBeenCalled();

    resolveRead(new Uint8Array([80]));

    await waitFor(() => {
      expect(mockShareAsync).toHaveBeenCalled();
    });
    expect(mockClose).toHaveBeenCalled();
  });

  it("shows an info alert without reporting to Sentry when the export is too large", async () => {
    jest.spyOn(NativeAlert, "alert");
    mockReadBytes.mockResolvedValueOnce(new Uint8Array([60]));

    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(NativeAlert.alert).toHaveBeenCalledWith("Large export", "Large exports arrive by email.");
    });
    expect(mockCaptureException).not.toHaveBeenCalled();
    expect(mockDelete).toHaveBeenCalled();
    expect(mockShareAsync).not.toHaveBeenCalled();
  });

  it("retries once when the download produces an empty file and shares the successful retry", async () => {
    mockReadBytes.mockResolvedValueOnce(new Uint8Array([]));

    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(mockShareAsync).toHaveBeenCalledWith("file:///cache/sales.csv", {
        UTI: "public.comma-separated-values-text",
        mimeType: "text/csv",
        dialogTitle: "Export all sales",
      });
    });
    expect(mockDownloadFileAsync).toHaveBeenCalledTimes(2);
    expect(mockCaptureException).not.toHaveBeenCalled();
  });

  it("treats a download that stays empty after the retry as a failure and deletes the file", async () => {
    jest.spyOn(NativeAlert, "alert");
    mockReadBytes.mockResolvedValueOnce(new Uint8Array([])).mockResolvedValueOnce(new Uint8Array([]));

    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(NativeAlert.alert).toHaveBeenCalledWith("Download failed", "Failed to download file");
    });
    expect(mockDownloadFileAsync).toHaveBeenCalledTimes(2);
    expect(mockCaptureException).toHaveBeenCalled();
    expect(mockDelete).toHaveBeenCalled();
    expect(mockShareAsync).not.toHaveBeenCalled();
  });

  it("still surfaces the large-export notice even if deleting the temp file fails", async () => {
    jest.spyOn(NativeAlert, "alert");
    mockReadBytes.mockResolvedValueOnce(new Uint8Array([60]));
    mockDelete.mockImplementationOnce(() => {
      throw new Error("delete failed");
    });

    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(NativeAlert.alert).toHaveBeenCalledWith("Large export", "Large exports arrive by email.");
    });
    expect(mockShareAsync).not.toHaveBeenCalled();
  });

  it("reports download failures", async () => {
    jest.spyOn(NativeAlert, "alert");
    mockIsSharingAvailableAsync.mockResolvedValueOnce(false);

    render(<SalesExportScreen />);

    fireEvent.press(screen.getByText("Download CSV"));

    await waitFor(() => {
      expect(NativeAlert.alert).toHaveBeenCalledWith("Download failed", "Sharing is not available on this device");
    });
    expect(mockCaptureException).toHaveBeenCalledWith(expect.any(Error));
  });
});
