import { useExportAllSalesAction } from "@/components/use-export-all-sales-action";
import { renderHook } from "@testing-library/react-native";
import { Alert as NativeAlert } from "react-native";

const mockPush = jest.fn();
let mockIsCreator: boolean | null = true;

jest.mock("expo-router", () => ({
  useRouter: () => ({ push: mockPush }),
}));

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({ isCreator: mockIsCreator }),
}));

describe("useExportAllSalesAction", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockIsCreator = true;
  });

  it("shows confirmation before opening the in-app export page", () => {
    jest.spyOn(NativeAlert, "alert");
    const { result } = renderHook(() => useExportAllSalesAction());

    expect(result.current?.label).toBe("Export all sales");
    result.current?.onPress();

    expect(NativeAlert.alert).toHaveBeenCalledWith(
      "Export all sales",
      "You'll get a CSV of every sale you've made. Large exports arrive by email.",
      expect.any(Array),
    );
    expect(mockPush).not.toHaveBeenCalled();

    const buttons = (NativeAlert.alert as jest.Mock).mock.calls[0][2] as { text: string; onPress?: () => void }[];
    buttons.find((button) => button.text === "Export")?.onPress?.();

    expect(mockPush).toHaveBeenCalledWith("/sales-export");
  });

  it("keeps the action available while the creator status is unknown", () => {
    mockIsCreator = null;

    const { result } = renderHook(() => useExportAllSalesAction());

    expect(result.current?.label).toBe("Export all sales");
  });

  it("offers no export to an account that has never sold anything", () => {
    mockIsCreator = false;

    const { result } = renderHook(() => useExportAllSalesAction());

    expect(result.current).toBeUndefined();
  });
});
