import { SheetHeader, SheetTitle } from "@/components/ui/sheet";
import { fireEvent, render, screen } from "@testing-library/react-native";

describe("SheetHeader", () => {
  it("has a close button that screen readers can name", () => {
    const handleClose = jest.fn();
    render(
      <SheetHeader onClose={handleClose}>
        <SheetTitle>Sale details</SheetTitle>
      </SheetHeader>,
    );

    fireEvent.press(screen.getByRole("button", { name: "Close" }));

    expect(handleClose).toHaveBeenCalledTimes(1);
  });
});
