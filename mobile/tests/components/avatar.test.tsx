import { Avatar } from "@/components/avatar";
import { render, screen } from "@testing-library/react-native";
import { Image } from "react-native";

jest.mock("@/components/styled", () => ({ StyledImage: jest.requireActual("react-native").Image }));

describe("Avatar", () => {
  it("shows the profile picture when there is one", () => {
    render(<Avatar name="Ada" url="https://example.com/ada.png" />);

    expect(screen.UNSAFE_getByType(Image).props.source).toEqual({ uri: "https://example.com/ada.png" });
    expect(screen.queryByText("A")).toBeNull();
  });

  it("falls back to the first letter of the name", () => {
    render(<Avatar name="ada" url={null} />);

    expect(screen.getByText("A")).toBeTruthy();
  });

  it("keeps an emoji at the start of a name in one piece", () => {
    render(<Avatar name="🦊 Fox prints" />);

    expect(screen.getByText("🦊")).toBeTruthy();
  });

  it("shows a generic person while the account is unknown", () => {
    render(<Avatar />);

    expect(screen.UNSAFE_queryAllByProps({ name: "user" }).length).toBeGreaterThan(0);
  });
});
