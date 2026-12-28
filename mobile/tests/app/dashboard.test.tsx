import Dashboard from "@/app/(tabs)/dashboard";
import { useSalesAnalytics } from "@/components/dashboard/use-sales-analytics";
import { useSales } from "@/components/sales/use-sales";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import { FlatList } from "react-native";

jest.mock("expo-router", () => ({ useRouter: () => ({ push: jest.fn() }), useIsFocused: () => true }));
jest.mock("react-native-track-player", () => ({ useActiveTrack: () => undefined }));
jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ isLoading: false, isCreator: true }) }));
jest.mock("@/components/dashboard/sale-detail-modal", () => ({ SaleDetailModal: () => null }));
jest.mock("@/components/dashboard/use-sales-analytics", () => ({ useSalesAnalytics: jest.fn() }));
jest.mock("@/components/mini-audio-player", () => ({ MiniAudioPlayer: () => null }));
jest.mock("@/components/sales/use-sales", () => ({ useSales: jest.fn() }));
jest.mock("@/components/styled", () => ({ StyledImage: () => null }));
jest.mock("@/components/ui/segmented-control", () => ({ SegmentedControl: () => null }));

const sale = {
  id: "sale-1",
  product_name: "Zine layout guide",
  product_thumbnail_url: null,
  formatted_total_price: "$12",
  email: "ada@example.com",
  timestamp: "2 hours ago",
};

const defaultTotals = {
  data: { formatted_revenue: "$148", sales_count: 9, purchases: [sale] } as object | undefined,
  timeRange: "day",
  setTimeRange: jest.fn(),
  isLoading: false,
  isLoadingError: false,
  isRefetchError: false,
  refetch: jest.fn(),
};
const defaultAllSales = {
  sales: [sale],
  isLoading: false,
  isLoadingError: false,
  isRefetchError: false,
  hasNextPage: false,
  isFetchingNextPage: false,
  isFetchNextPageError: false,
  refetch: jest.fn(),
  fetchNextPage: jest.fn(),
};

const renderDashboard = ({
  totals = {},
  allSales = {},
}: { totals?: Partial<typeof defaultTotals>; allSales?: Partial<typeof defaultAllSales> } = {}) => {
  jest.mocked(useSalesAnalytics).mockReturnValue({ ...defaultTotals, ...totals } as never);
  jest.mocked(useSales).mockReturnValue({ ...defaultAllSales, ...allSales } as never);
  render(<Dashboard />);
};

beforeEach(() => jest.clearAllMocks());

describe("Dashboard", () => {
  it("shows the total with the sales behind it", () => {
    renderDashboard();

    expect(screen.getByText("$148")).toBeTruthy();
    expect(screen.getByText("from 9 sales")).toBeTruthy();
    expect(screen.getByText("ada@example.com")).toBeTruthy();
    expect(screen.queryByText(/Couldn't/)).toBeNull();
  });

  it("keeps the total and the sales when a refresh fails, and says so", async () => {
    renderDashboard({ totals: { isRefetchError: true } });

    expect(screen.getByText("$148")).toBeTruthy();
    expect(screen.getByText("ada@example.com")).toBeTruthy();
    expect(screen.getByText("Couldn't refresh.")).toBeTruthy();

    await act(async () => fireEvent.press(screen.getByText("Retry")));
    expect(defaultTotals.refetch).toHaveBeenCalledTimes(1);
  });

  it("offers a retry in place of a zero total when the sales never loaded", () => {
    renderDashboard({ totals: { data: undefined, isLoadingError: true } });

    expect(screen.queryByText("$0")).toBeNull();
    expect(screen.queryByText("No sales found")).toBeNull();
    expect(screen.getByText("Couldn't load sales.")).toBeTruthy();

    fireEvent.press(screen.getByText("Try again"));
    expect(defaultTotals.refetch).toHaveBeenCalledTimes(1);
  });

  it("lists all sales when only their total failed", () => {
    renderDashboard({ totals: { timeRange: "all", data: undefined, isLoadingError: true } });

    expect(screen.getByText("ada@example.com")).toBeTruthy();
    expect(screen.getByText("Couldn't load totals.")).toBeTruthy();

    fireEvent.press(screen.getByText("Retry"));
    expect(defaultTotals.refetch).toHaveBeenCalledTimes(1);
    expect(defaultAllSales.refetch).not.toHaveBeenCalled();
  });

  it("shows one message with one retry when neither the total nor the sales loaded", async () => {
    renderDashboard({
      totals: { timeRange: "all", data: undefined, isLoadingError: true },
      allSales: { sales: [], isLoadingError: true },
    });

    expect(screen.getAllByText(/Couldn't/)).toHaveLength(1);

    await act(async () => fireEvent.press(screen.getByText("Try again")));
    expect(defaultTotals.refetch).toHaveBeenCalledTimes(1);
    expect(defaultAllSales.refetch).toHaveBeenCalledTimes(1);
  });

  it("loads more of all sales at the end of the list", () => {
    renderDashboard({ totals: { timeRange: "all" }, allSales: { hasNextPage: true } });

    fireEvent(screen.UNSAFE_getByType(FlatList), "endReached");

    expect(defaultAllSales.fetchNextPage).toHaveBeenCalledTimes(1);
  });

  it("waits for a retry after more sales failed to load", () => {
    renderDashboard({ totals: { timeRange: "all" }, allSales: { hasNextPage: true, isFetchNextPageError: true } });

    fireEvent(screen.UNSAFE_getByType(FlatList), "endReached");
    expect(defaultAllSales.fetchNextPage).not.toHaveBeenCalled();

    expect(screen.getByText("Couldn't load more sales.")).toBeTruthy();
    fireEvent.press(screen.getByText("Retry"));
    expect(defaultAllSales.fetchNextPage).toHaveBeenCalledTimes(1);
  });
});
