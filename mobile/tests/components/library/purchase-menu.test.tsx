import { PurchaseMenu } from "@/components/library/purchase-menu";
import type { Purchase } from "@/components/library/use-purchases";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render as renderBare, screen } from "@testing-library/react-native";

const mockPush = jest.fn();
const mockRequestAPI = jest.fn();

jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ accessToken: "token" }) }));
jest.mock("@/lib/request", () => ({
  ...jest.requireActual("@/lib/request"),
  requestAPI: (path: string) => mockRequestAPI(path),
}));

jest.mock("expo-router", () => {
  const { Text } = jest.requireActual("react-native");
  const Children = ({ children }: { children?: React.ReactNode }) => children;
  const MenuAction = ({ children, onPress }: { children: string; onPress: () => void }) => (
    <Text onPress={onPress}>{children}</Text>
  );
  return {
    Stack: { Toolbar: Object.assign(Children, { Menu: Children, MenuAction }) },
    useRouter: () => ({ push: mockPush }),
  };
});

const purchase = { name: "Zine", purchase_id: "abc", purchase_email: "mira@example.com" } as Purchase;

const render = (element: React.ReactElement) => {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: 0 } } });
  return renderBare(element, {
    wrapper: ({ children }) => <QueryClientProvider client={client}>{children}</QueryClientProvider>,
  });
};

describe("PurchaseMenu", () => {
  beforeEach(() => {
    mockPush.mockClear();
    mockRequestAPI.mockReset();
  });

  it("asks for the email and the membership when the purchase comes without them", async () => {
    mockRequestAPI.mockResolvedValue({ product: { ...purchase, subscription_data: { id: "sub" } } });
    render(<PurchaseMenu purchase={{ ...purchase, purchase_email: undefined }} />);

    fireEvent.press(await screen.findByText("Manage membership"));
    expect(mockRequestAPI).toHaveBeenCalledWith("mobile/purchases/purchase_attributes/abc");
    expect(mockPush).toHaveBeenCalledWith({
      pathname: "/web/[page]",
      params: { page: "membership", id: "sub", email: "mira@example.com" },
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
    expect(mockPush).toHaveBeenCalledWith({
      pathname: "/web/[page]",
      params: { page: "membership", id: "sub", email: "mira@example.com" },
    });
  });

  it("shows nothing without the ID of the purchase", () => {
    render(<PurchaseMenu purchase={{ ...purchase, purchase_id: undefined }} />);
    expect(screen.queryByText("View receipt")).toBeNull();
  });
});
