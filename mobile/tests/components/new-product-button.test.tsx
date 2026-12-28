import { NewProductButton } from "@/components/new-product-button";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import * as Haptics from "expo-haptics";
import { EmitterSubscription, Keyboard } from "react-native";

const mockNavigate = jest.fn();

jest.mock("expo-router", () => ({ useRouter: () => ({ navigate: mockNavigate }) }));
jest.mock("expo-haptics", () => ({ impactAsync: jest.fn(), ImpactFeedbackStyle: { Light: "light" } }));

afterEach(() => jest.restoreAllMocks());

describe("NewProductButton", () => {
  it("opens the new product page with a light tap", () => {
    render(<NewProductButton bottomInset={0} />);

    fireEvent.press(screen.getByRole("button", { name: "New product" }));

    expect(mockNavigate).toHaveBeenCalledWith("/create-product");
    expect(Haptics.impactAsync).toHaveBeenCalledWith("light");
  });

  it("makes room while the keyboard is open", () => {
    const listeners: Record<string, () => void> = {};
    jest.spyOn(Keyboard, "addListener").mockImplementation((event, listener) => {
      listeners[event] = listener as () => void;
      return { remove: jest.fn() } as unknown as EmitterSubscription;
    });
    render(<NewProductButton bottomInset={0} />);

    act(() => listeners.keyboardWillShow!());
    expect(screen.queryByRole("button", { name: "New product" })).toBeNull();

    act(() => listeners.keyboardWillHide!());
    expect(screen.getByRole("button", { name: "New product" })).toBeTruthy();
  });
});
