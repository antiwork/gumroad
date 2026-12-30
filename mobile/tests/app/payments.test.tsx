import { fireEvent, render, screen } from "@testing-library/react-native";

const mockUseAuth = jest.fn();
const mockSafeOpenURL = jest.fn();
const mockInjectJavaScript = jest.fn();
const mockPostMessage = jest.fn();

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => mockUseAuth(),
}));

jest.mock("@/lib/open-url", () => ({
  safeOpenURL: (url: string) => mockSafeOpenURL(url),
}));

jest.mock("expo-router", () => ({
  useFocusEffect: jest.fn(),
  useNavigation: () => ({ dispatch: jest.fn() }),
  usePreventRemove: jest.fn(),
  useRouter: () => ({ push: jest.fn() }),
  Stack: {
    Screen: ({ options }: { options?: { headerRight?: () => React.ReactNode } }) => {
      const React = require("react");
      return React.createElement(React.Fragment, null, options?.headerRight?.());
    },
  },
}));

jest.mock("@sentry/react-native", () => ({
  captureException: jest.fn(),
}));

jest.mock("react-native-webview", () => {
  const React = require("react");
  const { View } = require("react-native");
  return {
    WebView: React.forwardRef(function MockWebView(props: Record<string, unknown>, ref: unknown) {
      React.useImperativeHandle(ref, () => ({ injectJavaScript: mockInjectJavaScript, postMessage: mockPostMessage }));
      return React.createElement(View, { testID: "payments-webview", ...props });
    }),
  };
});

import PayoutSettingsScreen from "@/app/settings/payments";

const expectedUrl =
  "https://example.com/settings/payments?display=mobile_app&access_token=test-access-token&mobile_token=test-mobile-token";

describe("PayoutSettingsScreen", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUseAuth.mockReturnValue({ isLoading: false, accessToken: "test-access-token" });
  });

  it("loads the authenticated payouts page inside the WebView", () => {
    render(<PayoutSettingsScreen />);

    const source = screen.getByTestId("payments-webview").props.source as { uri: string };
    expect(source.uri).toContain("display=mobile_app");
    expect(source.uri).toContain("access_token=test-access-token");
    expect(source.uri).toContain("mobile_token=test-mobile-token");
    expect(source.uri).toBe(expectedUrl);

    const props = screen.getByTestId("payments-webview").props;
    expect(props.incognito).toBe(true);
    expect(props.sharedCookiesEnabled).toBeUndefined();
    expect(props.setSupportMultipleWindows).toBe(true);
    expect(props.javaScriptCanOpenWindowsAutomatically).toBe(true);
  });

  it("keeps payment-provider and Gumroad navigation in the WebView and opens unrelated links outside it", () => {
    render(<PayoutSettingsScreen />);

    const shouldStart = screen.getByTestId("payments-webview").props.onShouldStartLoadWithRequest as (request: {
      url: string;
      mainDocumentURL?: string;
    }) => boolean;

    expect(shouldStart({ url: "https://connect-js.stripe.com/v1.0/connect.js" })).toBe(true);
    expect(shouldStart({ url: "https://example.com/settings/payments" })).toBe(true);
    expect(shouldStart({ url: "about:blank" })).toBe(true);

    expect(shouldStart({ url: "https://external.example/test" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://external.example/test");
  });

  it("hands non-web scheme navigations to the OS instead of loading them in the WebView", () => {
    render(<PayoutSettingsScreen />);

    const shouldStart = screen.getByTestId("payments-webview").props.onShouldStartLoadWithRequest as (request: {
      url: string;
      mainDocumentURL?: string;
    }) => boolean;

    expect(shouldStart({ url: "intent://pay/#Intent;scheme=upi;end" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("intent://pay/#Intent;scheme=upi;end");

    mockSafeOpenURL.mockClear();
    expect(shouldStart({ url: "mailto:support@example.com" })).toBe(false);
    expect(mockSafeOpenURL).toHaveBeenCalledWith("mailto:support@example.com");
  });

  it("opens target=_blank help links externally but keeps provider popups in the WebView", () => {
    render(<PayoutSettingsScreen />);

    const onOpenWindow = screen.getByTestId("payments-webview").props.onOpenWindow as (event: {
      nativeEvent: { targetUrl: string };
    }) => void;

    onOpenWindow({ nativeEvent: { targetUrl: "https://example.com/help/article/260-your-payout-settings-page" } });
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://example.com/help/article/260-your-payout-settings-page");

    mockSafeOpenURL.mockClear();
    onOpenWindow({ nativeEvent: { targetUrl: "https://connect.stripe.com/setup/s/abc" } });
    expect(mockSafeOpenURL).not.toHaveBeenCalled();
    expect(mockInjectJavaScript).toHaveBeenCalled();
  });

  it("saves the page from the header once the page has something to save", () => {
    render(<PayoutSettingsScreen />);

    fireEvent.press(screen.getByRole("button", { name: "Save" }));
    expect(mockPostMessage).not.toHaveBeenCalled();

    fireEvent(screen.getByTestId("payments-webview"), "message", {
      nativeEvent: { data: JSON.stringify({ type: "settingsCanUpdate", canUpdate: true }) },
    });
    fireEvent.press(screen.getByRole("button", { name: "Save" }));
    expect(mockPostMessage).toHaveBeenCalledWith(JSON.stringify({ type: "mobileAppSettingsSave" }));
  });
});
