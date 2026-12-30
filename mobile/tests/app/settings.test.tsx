/* eslint-disable import/first -- jest.mock must precede imports */
import { act, fireEvent, render, screen, within } from "@testing-library/react-native";

const BRAND_ACCOUNT_COUNT = 12;

const mockPush = jest.fn();
const mockBack = jest.fn();
const mockLogout = jest.fn();
const mockSwitchAccount = jest.fn();
const mockSafeOpenURL = jest.fn();
const mockUseUser = jest.fn();

jest.mock("expo-router", () => ({
  useRouter: () => ({ push: mockPush, back: mockBack }),
  useSegments: () => ["settings"],
}));
jest.mock("@/components/use-user", () => ({ useUser: () => mockUseUser() }));
jest.mock("@/lib/env", () => ({ env: { EXPO_PUBLIC_GUMROAD_URL: "https://example.com" } }));
jest.mock("@/lib/open-url", () => ({ safeOpenURL: (url: string) => mockSafeOpenURL(url) }));
jest.mock("react-native-webview", () => ({ WebView: () => null }));

const mockBrandAccounts = Array.from({ length: BRAND_ACCOUNT_COUNT }, (_, index) => ({
  accountId: `brand-${index}`,
  name: `Brand ${index}`,
  username: `brand${index}`,
  avatarUrl: null,
  accessToken: null,
  refreshToken: null,
}));

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({
    accounts: [
      {
        accountId: "member",
        name: "Member",
        username: "member",
        avatarUrl: null,
        accessToken: null,
        refreshToken: null,
      },
      ...mockBrandAccounts,
    ],
    activeAccountId: "member",
    isSwitchingAccount: false,
    switchAccount: mockSwitchAccount,
    logout: mockLogout,
  }),
}));

import Settings from "@/app/settings";

describe("Settings", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUseUser.mockReturnValue({ data: { name: "Member", email: "member@example.com" }, isLoading: false });
  });

  it("puts every settings section, including all switchable accounts, inside a scroll view", () => {
    render(<Settings />);

    const scrollView = within(screen.getByTestId("settings-scroll-view"));
    expect(scrollView.getByText("member@example.com")).toBeTruthy();
    expect(scrollView.getByText("Send feedback")).toBeTruthy();
    expect(scrollView.getByTestId("switch-account-brand-0")).toBeTruthy();
    expect(scrollView.getByTestId(`switch-account-brand-${BRAND_ACCOUNT_COUNT - 1}`)).toBeTruthy();
    expect(scrollView.getByText("Danger zone")).toBeTruthy();
  });

  it("does not navigate again after an account switch, which already resets the screens", async () => {
    mockSwitchAccount.mockResolvedValue(true);
    render(<Settings />);

    await act(async () => {
      fireEvent.press(screen.getByTestId("switch-account-brand-0"));
    });

    expect(mockSwitchAccount).toHaveBeenCalledWith("brand-0");
    expect(mockBack).not.toHaveBeenCalled();
  });

  it.each([
    ["Create a product", "/create-product"],
    ["Edit profile", "/settings/profile"],
    ["Payout settings", "/settings/payments"],
  ])("opens %s inside the app", (label, route) => {
    render(<Settings />);

    fireEvent.press(screen.getByText(label));

    expect(mockPush).toHaveBeenCalledWith(route);
  });

  it.each([
    ["Connect Claude or ChatGPT", "https://example.com/mcp"],
    ["Send feedback", "https://example.com/help?new_ticket=1"],
    ["Go to account deletion page", "https://example.com/settings/advanced"],
  ])("opens %s in the browser", (label, url) => {
    render(<Settings />);

    fireEvent.press(screen.getByText(label));

    expect(mockSafeOpenURL).toHaveBeenCalledWith(url);
  });

  it("still offers every other setting when the account cannot be loaded", () => {
    mockUseUser.mockReturnValue({ data: undefined, isLoading: false });

    render(<Settings />);

    expect(screen.queryByText("member@example.com")).toBeNull();
    expect(screen.getByText("Payout settings")).toBeTruthy();
    expect(screen.getByText("Log out")).toBeTruthy();
  });

  it("logs out", () => {
    render(<Settings />);

    fireEvent.press(screen.getByText("Log out"));

    expect(mockLogout).toHaveBeenCalledTimes(1);
  });
});
