import Preferences from "@/app/settings/preferences";
import { fireEvent, render, screen } from "@testing-library/react-native";

const mockPush = jest.fn();
const mockSafeOpenURL = jest.fn();

jest.mock("expo-router", () => ({ useRouter: () => ({ push: mockPush }) }));
jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ isCreator: true }) }));
jest.mock("@/lib/open-url", () => ({ safeOpenURL: (url: string) => mockSafeOpenURL(url) }));

describe("Preferences", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    render(<Preferences />);
  });

  it("opens the social accounts in the browser, where the sign-in to the other sites works", () => {
    fireEvent.press(screen.getByRole("link", { name: "Social accounts" }));
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://example.com/settings/social_connections");
    expect(mockPush).not.toHaveBeenCalled();
  });

  it("opens the page to delete the account inside the app", () => {
    fireEvent.press(screen.getByRole("button", { name: "Delete your account" }));
    expect(mockPush).toHaveBeenCalledWith({ pathname: "/web/[page]", params: { page: "advanced" } });
  });
});
