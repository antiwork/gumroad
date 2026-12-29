import { isHiddenFromAccessibility, render, screen } from "@testing-library/react-native";
import { LineIcon, LogoIcon, SolidIcon } from "@/components/icon";

describe("icons", () => {
  it("are hidden from screen readers, which read the glyph as part of the label around it", () => {
    render(
      <>
        <LineIcon testID="line" name="music" />
        <SolidIcon testID="solid" name="play" />
        <LogoIcon testID="logo" name="apple" />
      </>,
    );

    for (const id of ["line", "solid", "logo"]) {
      expect(isHiddenFromAccessibility(screen.getByTestId(id, { includeHiddenElements: true }))).toBe(true);
    }
  });
});
