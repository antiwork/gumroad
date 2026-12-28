import { useNavigationTheme } from "@/components/use-navigation-theme";
import { renderHook } from "@testing-library/react-native";

let mockTheme = "light";

jest.mock("uniwind", () => ({
  ...jest.requireActual("uniwind"),
  useUniwind: () => ({ theme: mockTheme }),
  useCSSVariable: (names: string[]) => names,
}));

describe("useNavigationTheme", () => {
  it("follows the app's theme so system bars and glass match the page", () => {
    const { result, rerender } = renderHook(() => useNavigationTheme());
    expect(result.current.dark).toBe(false);

    mockTheme = "dark";
    rerender({});
    expect(result.current.dark).toBe(true);
    expect(result.current.colors).toMatchObject({ background: "--color-background", text: "--color-foreground" });
  });
});
