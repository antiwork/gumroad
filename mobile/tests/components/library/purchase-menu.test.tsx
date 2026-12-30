import { PurchaseMenu } from "@/components/library/purchase-menu";
import type { Purchase } from "@/components/library/use-purchases";
import type { MenuComponentProps } from "@expo/ui/community/menu";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, fireEvent, render as renderBare, screen, waitFor } from "@testing-library/react-native";
import { Platform } from "react-native";

const originalPlatform = Platform.OS;
const mockPush = jest.fn();
const mockRequestAPI = jest.fn();
const mockSafeOpenURL = jest.fn();

jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ accessToken: "token" }) }));
jest.mock("@/lib/open-url", () => ({ safeOpenURL: (url: string) => mockSafeOpenURL(url) }));
jest.mock("@/lib/request", () => ({
  ...jest.requireActual("@/lib/request"),
  requestAPI: (path: string) => mockRequestAPI(path),
}));

jest.mock("@expo/ui/community/menu", () => {
  const { Text } = jest.requireActual("react-native");
  return {
    MenuView: ({ actions, onPressAction }: MenuComponentProps) =>
      actions.map(({ id, title, attributes }) => (
        <Text
          key={id}
          accessibilityState={{ disabled: attributes?.disabled }}
          onPress={() => onPressAction?.({ nativeEvent: { event: id ?? title } })}
        >
          {title}
        </Text>
      )),
  };
});

jest.mock("expo-router", () => {
  const { Text } = jest.requireActual("react-native");
  const Children = ({ children }: { children?: React.ReactNode }) => children;
  const MenuAction = ({
    children,
    disabled,
    onPress,
  }: {
    children: string;
    disabled?: boolean;
    onPress?: () => void;
  }) => (
    <Text accessibilityState={{ disabled }} onPress={onPress}>
      {children}
    </Text>
  );
  return {
    Stack: { Toolbar: Object.assign(Children, { Menu: Children, MenuAction }) },
    useRouter: () => ({ push: mockPush }),
  };
});

const purchase = { name: "Zine", purchase_id: "abc", purchase_email: "mira@example.com" } as Purchase;

const render = (element: React.ReactElement) => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: 2, gcTime: 0 } } });
  return renderBare(element, {
    wrapper: ({ children }) => <QueryClientProvider client={client}>{children}</QueryClientProvider>,
  });
};

describe("PurchaseMenu", () => {
  beforeEach(() => {
    mockPush.mockClear();
    mockRequestAPI.mockReset();
    mockSafeOpenURL.mockClear();
  });

  afterEach(() => {
    Platform.OS = originalPlatform;
    jest.useRealTimers();
  });

  it("asks for the membership when the purchase comes without it, and opens it in the browser", async () => {
    mockRequestAPI.mockResolvedValue({ product: { ...purchase, subscription_data: { id: "sub" } } });
    render(<PurchaseMenu purchase={{ ...purchase, purchase_email: undefined }} />);

    fireEvent.press(await screen.findByText("Manage membership"));
    expect(mockRequestAPI).toHaveBeenCalledWith("mobile/purchases/purchase_attributes/abc");
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://example.com/subscriptions/sub/manage");
    expect(mockPush).not.toHaveBeenCalled();
  });

  it.each(["ios", "android"] as const)(
    "waits for the purchase email before opening receipts and invoices on %s",
    async (platform) => {
      Platform.OS = platform;
      mockRequestAPI.mockResolvedValue({ product: purchase });
      render(<PurchaseMenu purchase={{ ...purchase, purchase_email: undefined }} />);

      expect(screen.getByText("View receipt")).toBeDisabled();
      expect(screen.getByText("Generate invoice")).toBeDisabled();
      expect(screen.getByText("Write a review")).toBeEnabled();

      await waitFor(() => expect(screen.getByText("Generate invoice")).toBeEnabled());
      expect(screen.getByText("View receipt")).toBeEnabled();
      fireEvent.press(screen.getByText("Generate invoice"));
      expect(mockPush).toHaveBeenCalledWith({
        pathname: "/web/[page]",
        params: { page: "invoice", id: "abc", email: "mira@example.com" },
      });
    },
  );

  it("offers manual confirmation if the email lookup stalls", () => {
    jest.useFakeTimers();
    mockRequestAPI.mockReturnValue(new Promise(() => {}));
    render(<PurchaseMenu purchase={{ ...purchase, purchase_email: undefined }} />);

    expect(screen.getByText("Generate invoice")).toBeDisabled();
    act(() => {
      jest.advanceTimersByTime(3_000);
    });
    expect(screen.getByText("View receipt")).toBeEnabled();
    fireEvent.press(screen.getByText("Generate invoice"));
    expect(mockPush).toHaveBeenCalledWith({
      pathname: "/web/[page]",
      params: { page: "invoice", id: "abc", email: undefined },
    });
  });

  it("lets the buyer enter the email on the invoice page if the lookup fails", async () => {
    mockRequestAPI.mockRejectedValue(new Error("Could not load the purchase"));
    render(<PurchaseMenu purchase={{ ...purchase, purchase_email: undefined }} />);

    expect(screen.getByText("Generate invoice")).toBeDisabled();
    await waitFor(() => expect(screen.getByText("Generate invoice")).toBeEnabled());
    fireEvent.press(screen.getByText("Generate invoice"));
    expect(mockPush).toHaveBeenCalledWith({
      pathname: "/web/[page]",
      params: { page: "invoice", id: "abc", email: undefined },
    });
  });

  it("opens the receipt of the purchase", () => {
    render(<PurchaseMenu purchase={purchase} />);
    fireEvent.press(screen.getByText("View receipt"));
    expect(mockPush).toHaveBeenCalledWith({
      pathname: "/web/[page]",
      params: { page: "receipt", id: "abc", email: "mira@example.com" },
    });
  });

  it("offers the membership only for a membership", () => {
    const { rerender } = render(<PurchaseMenu purchase={purchase} />);
    expect(screen.queryByText("Manage membership")).toBeNull();

    rerender(<PurchaseMenu purchase={{ ...purchase, subscription_data: { id: "sub" } }} />);
    fireEvent.press(screen.getByText("Manage membership"));
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://example.com/subscriptions/sub/manage");
    expect(mockPush).not.toHaveBeenCalled();
  });

  it("shows nothing without the ID of the purchase", () => {
    render(<PurchaseMenu purchase={{ ...purchase, purchase_id: undefined }} />);
    expect(screen.queryByText("View receipt")).toBeNull();
  });
});
