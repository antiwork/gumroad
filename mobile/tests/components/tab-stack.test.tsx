import AnalyticsLayout from "@/app/(tabs)/analytics/_layout";
import DashboardLayout from "@/app/(tabs)/dashboard/_layout";
import { render } from "@testing-library/react-native";
import { Platform } from "react-native";

const mockStack = jest.fn();

jest.mock("expo-router", () => {
  const Stack = (props: object) => {
    mockStack(props);
    return null;
  };
  return { Stack: Object.assign(Stack, { Screen: () => null, Toolbar: () => null }) };
});
jest.mock("uniwind", () => ({ useCSSVariable: (name: string) => name }));
jest.mock("@/components/account-button", () => ({ AccountButton: () => null }));
jest.mock("@/components/header-button", () => ({ HeaderButton: () => null }));
jest.mock("@/components/icon", () => ({ LineIcon: () => null }));
jest.mock("@/components/use-active-account-title", () => ({ useActiveAccountTitle: (title: string) => title }));
jest.mock("@/components/use-export-all-sales-action", () => ({ useExportAllSalesAction: () => undefined }));

const headerStyle = () => mockStack.mock.lastCall[0].screenOptions.headerStyle;

describe("TabStack", () => {
  const originalOS = Platform.OS;
  beforeEach(() => {
    Platform.OS = "android";
  });
  afterEach(() => {
    Platform.OS = originalOS;
  });

  it("gives the Analytics header the same background as the screen under it on Android", () => {
    render(<AnalyticsLayout />);

    expect(headerStyle()).toEqual({ backgroundColor: "--color-grouped" });
  });

  it("keeps the plain background for the header of the other tabs on Android", () => {
    render(<DashboardLayout />);

    expect(headerStyle()).toEqual({ backgroundColor: "--color-background" });
  });
});
