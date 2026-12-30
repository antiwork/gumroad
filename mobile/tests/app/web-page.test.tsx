import WebPage from "@/app/web/[page]";
import { render, screen } from "@testing-library/react-native";

let mockParams: Record<string, string> = {};
let mockAuth = { isLoading: false, isAuthenticated: true };

jest.mock("@/lib/auth-context", () => ({ useAuth: () => mockAuth }));

jest.mock("expo-router", () => {
  const { Text } = jest.requireActual("react-native");
  return {
    Redirect: ({ href }: { href: string }) => <Text>{`redirect ${href}`}</Text>,
    useLocalSearchParams: () => mockParams,
  };
});
jest.mock("@/components/web-page-screen", () => {
  const { Text } = jest.requireActual("react-native");
  return {
    WebPageScreen: ({ title, path, hasSave }: { title: string; path: string; hasSave?: boolean }) => (
      <Text>{`${title} ${path}${hasSave ? " save" : ""}`}</Text>
    ),
  };
});

describe("web page route", () => {
  it("shows a page of the catalogue", () => {
    mockParams = { page: "advanced" };
    render(<WebPage />);
    expect(screen.getByText("Advanced /settings/advanced save")).toBeTruthy();
  });

  it("shows a page of one purchase", () => {
    mockParams = { page: "receipt", id: "abc", email: "mira@example.com" };
    render(<WebPage />);
    expect(screen.getByText("Receipt /purchases/abc/receipt?email=mira%40example.com")).toBeTruthy();
  });

  it.each([{ page: "https://evil.example" }, { page: "receipt" }])("goes home for anything else: %p", (params) => {
    mockParams = params as Record<string, string>;
    render(<WebPage />);
    expect(screen.getByText("redirect /")).toBeTruthy();
  });

  it("goes to the sign-in screen when nobody is signed in", () => {
    mockParams = { page: "advanced" };
    mockAuth = { isLoading: false, isAuthenticated: false };
    render(<WebPage />);
    expect(screen.getByText("redirect /")).toBeTruthy();
  });
});
