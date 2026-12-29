import { useLibraryFilters } from "@/components/library/use-library-filters";
import { act, renderHook } from "@testing-library/react-native";

describe("useLibraryFilters", () => {
  describe("apiFilters", () => {
    it("returns default filters", () => {
      const { result } = renderHook(() => useLibraryFilters());
      expect(result.current.apiFilters).toEqual({ order: "date-desc", archived: false });
    });

    it("includes selected creators as seller param", () => {
      const { result } = renderHook(() => useLibraryFilters());
      act(() => result.current.handleCreatorToggle("seller-abc"));
      expect(result.current.apiFilters.seller).toEqual(["seller-abc"]);
    });

    it("includes archived flag", () => {
      const { result } = renderHook(() => useLibraryFilters());
      expect(result.current.apiFilters.archived).toBe(false);
      act(() => result.current.handleToggleArchived());
      expect(result.current.apiFilters.archived).toBe(true);
    });

    it("includes sort order", () => {
      const { result } = renderHook(() => useLibraryFilters());
      expect(result.current.apiFilters.order).toBe("date-desc");
      act(() => result.current.setSortBy("date-asc"));
      expect(result.current.apiFilters.order).toBe("date-asc");
    });
  });

  describe("hasActiveFilters", () => {
    it("returns false by default", () => {
      const { result } = renderHook(() => useLibraryFilters());
      expect(result.current.hasActiveFilters).toBe(false);
    });

    it("returns true when a creator is selected", () => {
      const { result } = renderHook(() => useLibraryFilters());
      act(() => result.current.handleCreatorToggle("seller-abc"));
      expect(result.current.hasActiveFilters).toBe(true);
    });

    it("returns true when showArchivedOnly is toggled", () => {
      const { result } = renderHook(() => useLibraryFilters());
      act(() => result.current.handleToggleArchived());
      expect(result.current.hasActiveFilters).toBe(true);
    });
  });

  describe("state handlers", () => {
    it("handleCreatorToggle adds and removes creators", () => {
      const { result } = renderHook(() => useLibraryFilters());
      act(() => result.current.handleCreatorToggle("seller-abc"));
      expect(result.current.selectedCreators.has("seller-abc")).toBe(true);

      act(() => result.current.handleCreatorToggle("seller-abc"));
      expect(result.current.selectedCreators.has("seller-abc")).toBe(false);
    });

    it("handleSelectAllCreators clears selection", () => {
      const { result } = renderHook(() => useLibraryFilters());
      act(() => result.current.handleCreatorToggle("seller-abc"));
      act(() => result.current.handleSelectAllCreators());
      expect(result.current.selectedCreators.size).toBe(0);
    });

    it("handleClearFilters resets creators and archived toggle", () => {
      const { result } = renderHook(() => useLibraryFilters());
      act(() => {
        result.current.handleCreatorToggle("seller-abc");
        result.current.handleToggleArchived();
      });
      expect(result.current.hasActiveFilters).toBe(true);

      act(() => result.current.handleClearFilters());
      expect(result.current.selectedCreators.size).toBe(0);
      expect(result.current.showArchivedOnly).toBe(false);
      expect(result.current.hasActiveFilters).toBe(false);
    });
  });
});
