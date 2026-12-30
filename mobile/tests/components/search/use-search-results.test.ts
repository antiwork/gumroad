import { useProducts } from "@/components/products/use-products";
import { usePurchases } from "@/components/library/use-purchases";
import { useSales } from "@/components/sales/use-sales";
import { useSearchResults } from "@/components/search/use-search-results";
import { renderHook } from "@testing-library/react-native";

let mockIsCreator: boolean | null = true;

jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ isCreator: mockIsCreator }) }));
jest.mock("@/components/products/use-products", () => ({ useProducts: jest.fn() }));
jest.mock("@/components/sales/use-sales", () => ({ useSales: jest.fn() }));
jest.mock("@/components/library/use-purchases", () => ({ usePurchases: jest.fn() }));

const query = (overrides: Record<string, unknown> = {}) => ({
  totalCount: 0,
  error: null,
  isFetching: false,
  isFetchingNextPage: false,
  isFetchNextPageError: false,
  hasNextPage: false,
  fetchNextPage: jest.fn(),
  refetch: jest.fn(),
  ...overrides,
});

const items = (count: number) => Array.from({ length: count }, (_, index) => ({ id: String(index) }));

const mockQueries = ({
  products = query({ products: [] }),
  sales = query({ sales: [] }),
  library = query({ purchases: [] }),
}: {
  products?: ReturnType<typeof query>;
  sales?: ReturnType<typeof query>;
  library?: ReturnType<typeof query>;
}) => {
  jest.mocked(useProducts).mockReturnValue(products as never);
  jest.mocked(useSales).mockReturnValue(sales as never);
  jest.mocked(usePurchases).mockReturnValue(library as never);
};

beforeEach(() => {
  jest.clearAllMocks();
  mockIsCreator = true;
});

describe("useSearchResults", () => {
  it("previews the first results of every section that has any", () => {
    mockQueries({
      products: query({ products: items(5), totalCount: 12 }),
      library: query({ purchases: items(1), totalCount: 1 }),
    });

    const { result } = renderHook(() => useSearchResults("zine", "all"));

    expect(result.current.isPreview).toBe(true);
    expect(result.current.sections.map(({ title, data, totalCount }) => [title, data.length, totalCount])).toEqual([
      ["Products", 3, 12],
      ["Library", 1, 1],
    ]);
  });

  it("waits for the new search instead of showing results from the previous text", () => {
    mockQueries({ sales: query({ sales: items(1), totalCount: 1 }) });

    const { result } = renderHook(() => useSearchResults("ada", "sales", true));

    expect(result.current.sections).toEqual([]);
    expect(result.current.isSearching).toBe(true);
    expect(useSales).toHaveBeenCalledWith("ada", false);
  });

  it("shows only sections with results for the current query, even during a refresh", () => {
    const previous = { isPlaceholderData: true, isFetching: true, totalCount: 12 };
    mockQueries({
      products: query({ products: items(5), ...previous }),
      sales: query({ sales: items(1), isFetching: true, totalCount: 1 }),
      library: query({ purchases: items(2), ...previous }),
    });

    const { result } = renderHook(() => useSearchResults("zine", "all"));

    expect(result.current.sections.map(({ id }) => id)).toEqual(["sales"]);
  });

  it("hides the previous buyer's sales while loading an empty search", () => {
    mockQueries({ sales: query({ sales: items(5), totalCount: 5, isPlaceholderData: true, isFetching: true }) });
    const { result, rerender } = renderHook(() => useSearchResults("ben", "sales"));

    expect(result.current.isSearching).toBe(true);
    expect(result.current.sections).toEqual([]);

    mockQueries({});
    rerender(undefined);
    expect(result.current.isSearching).toBe(false);
    expect(result.current.sections).toEqual([]);
  });

  it("shows all loaded results and loads more when narrowed to one section", () => {
    const sales = query({ sales: items(20), totalCount: 45, hasNextPage: true });
    mockQueries({ sales });

    const { result } = renderHook(() => useSearchResults("ada", "sales"));

    expect(result.current.isPreview).toBe(false);
    expect(result.current.sections[0]?.data).toHaveLength(20);
    expect(useProducts).toHaveBeenCalledWith("ada", false);
    expect(usePurchases).toHaveBeenCalledWith({ q: "ada" }, expect.objectContaining({ enabled: false }));

    result.current.fetchNextPage();
    expect(sales.fetchNextPage).toHaveBeenCalledTimes(1);
  });

  it("does not page through a preview", () => {
    const products = query({ products: items(20), totalCount: 45, hasNextPage: true });
    mockQueries({ products });

    const { result } = renderHook(() => useSearchResults("zine", "all"));
    result.current.fetchNextPage();

    expect(products.fetchNextPage).not.toHaveBeenCalled();
  });

  it("waits for a retry after more results failed to load", () => {
    const failure = { error: new Error("offline"), isFetchNextPageError: true };
    const sales = query({ sales: items(20), totalCount: 45, hasNextPage: true, ...failure });
    mockQueries({ sales });

    const { result } = renderHook(() => useSearchResults("ada", "sales"));

    result.current.fetchNextPage();
    expect(sales.fetchNextPage).not.toHaveBeenCalled();

    result.current.retry();
    expect(sales.fetchNextPage).toHaveBeenCalledTimes(1);
  });

  it("searches only the library for an account that has never sold", () => {
    mockIsCreator = false;
    mockQueries({ library: query({ purchases: items(8), totalCount: 8 }) });

    const { result } = renderHook(() => useSearchResults("yoga", "all"));

    expect(useProducts).toHaveBeenCalledWith("yoga", false);
    expect(useSales).toHaveBeenCalledWith("yoga", false);
    expect(result.current.isPreview).toBe(false);
    expect(result.current.sections[0]?.data).toHaveLength(8);
  });

  it("retries only what failed", () => {
    const products = query({ products: items(1), totalCount: 1 });
    const sales = query({ sales: [], error: new Error("offline") });
    const library = query({ purchases: items(3), error: new Error("offline"), isFetchNextPageError: true });
    mockQueries({ products, sales, library });

    const { result } = renderHook(() => useSearchResults("zine", "all"));
    expect(result.current.hasFailed).toBe(true);
    result.current.retry();

    expect(products.refetch).not.toHaveBeenCalled();
    expect(sales.refetch).toHaveBeenCalledTimes(1);
    expect(library.fetchNextPage).toHaveBeenCalledTimes(1);
    expect(library.refetch).not.toHaveBeenCalled();
  });
});
