import { NewProductButton } from "@/components/new-product-button";
import { fireEvent, render, screen } from "@testing-library/react-native";
import * as Haptics from "expo-haptics";

const mockPush = jest.fn();

jest.mock("expo-router", () => ({ useRouter: () => ({ push: mockPush }) }));
jest.mock("expo-haptics", () => ({ impactAsync: jest.fn(), ImpactFeedbackStyle: { Light: "light" } }));

describe("NewProductButton", () => {
  it("opens the new product page with a light tap", () => {
    render(<NewProductButton bottomInset={0} />);

    fireEvent.press(screen.getByRole("button", { name: "New product" }));

    expect(mockPush).toHaveBeenCalledWith("/create-product");
    expect(Haptics.impactAsync).toHaveBeenCalledWith("light");
  });
});
