import { usePullToRefresh } from "@/components/use-pull-to-refresh";
import { act, renderHook } from "@testing-library/react-native";

jest.mock("uniwind", () => ({ useCSSVariable: (names: string[]) => names }));

describe("usePullToRefresh", () => {
  it("gives the refresh control the app's colors on both platforms", () => {
    const { result } = renderHook(() => usePullToRefresh(() => Promise.resolve()));

    expect(result.current.refreshControlProps).toMatchObject({
      tintColor: "--color-accent",
      colors: ["--color-accent"],
      progressBackgroundColor: "--color-card",
    });
  });

  it("is refreshing until the refresh ends", async () => {
    let finish = () => {};
    const refresh = () => new Promise<void>((resolve) => (finish = resolve));
    const { result } = renderHook(() => usePullToRefresh(refresh));
    expect(result.current.refreshControlProps.refreshing).toBe(false);

    let refreshed = Promise.resolve();
    act(() => {
      refreshed = result.current.refreshControlProps.onRefresh();
    });
    expect(result.current.refreshControlProps.refreshing).toBe(true);

    await act(async () => {
      finish();
      await refreshed;
    });
    expect(result.current.refreshControlProps.refreshing).toBe(false);
  });
});
