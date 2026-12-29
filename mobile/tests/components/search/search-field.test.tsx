import { fireEvent, render, screen } from "@testing-library/react-native";
import { createRef } from "react";
import { Platform } from "react-native";

jest.mock("@/components/account-button", () => ({ AccountButton: () => null }));

jest.replaceProperty(Platform, "OS", "android");
const { SearchField } = jest.requireActual<typeof import("@/components/search/search-field")>(
  "@/components/search/search-field",
);

describe("SearchField on Android", () => {
  it("passes on the typed text and shows the clear button only when there is text", () => {
    const onChangeText = jest.fn();
    const onCancel = jest.fn();
    const field = (value: string) => (
      <SearchField
        ref={createRef()}
        value={value}
        placeholder="Search"
        onChangeText={onChangeText}
        onCancel={onCancel}
      />
    );
    const { rerender } = render(field(""));
    expect(screen.queryByRole("button", { name: "Clear search" })).toBeNull();

    fireEvent.changeText(screen.getByPlaceholderText("Search"), "zine");
    expect(onChangeText).toHaveBeenCalledWith("zine");

    rerender(field("zine"));
    fireEvent.press(screen.getByRole("button", { name: "Clear search" }));
    expect(onCancel).toHaveBeenCalledTimes(1);
  });
});
