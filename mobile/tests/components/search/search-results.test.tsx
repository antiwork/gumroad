import { SearchResults } from "@/components/search/search-results";
import { useSearchResults } from "@/components/search/use-search-results";
import { fireEvent, render, screen } from "@testing-library/react-native";

const mockPush = jest.fn();
const mockSafeOpenURL = jest.fn();
const mockSaleDetailModal = jest.fn();

jest.mock("expo-router", () => ({ useRouter: () => ({ push: mockPush }) }));
jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ isCreator: true }) }));
jest.mock("@/lib/open-url", () => ({ safeOpenURL: (url: string) => mockSafeOpenURL(url) }));
jest.mock("@/components/styled", () => ({ StyledImage: () => null }));
jest.mock("@/components/search/use-search-results", () => ({ useSearchResults: jest.fn() }));
jest.mock("@/components/dashboard/sale-detail-modal", () => ({
  SaleDetailModal: (props: { saleId: string | null }) => {
    mockSaleDetailModal(props);
    return null;
  },
}));

const product = {
  id: "product-1",
  name: "Zine layout guide",
  permalink: "zine",
  price_formatted: "$12",
  status: "published",
  can_edit: true,
};
const sale = {
  id: "sale-1",
  product_name: "Freelance planner",
  formatted_total_price: "$12",
  email: "ada@example.com",
  timestamp: "2 hours ago",
};
const purchase = {
  purchase_id: "purchase-1",
  name: "Zine paper samples",
  creator_name: "Paper Shop",
  url_redirect_token: "token-1",
  url_redirect_external_id: "redirect-1",
};

const defaultResults = {
  sections: [
    { id: "products", title: "Products", totalCount: 12, data: [{ kind: "product", product }] },
    { id: "sales", title: "Sales", totalCount: 1, data: [{ kind: "sale", sale }] },
    { id: "library", title: "Library", totalCount: 1, data: [{ kind: "purchase", purchase }] },
  ],
  isPreview: true,
  isSearching: false,
  isFetchingNextPage: false,
  hasFailed: false,
  fetchNextPage: jest.fn(),
  retry: jest.fn(),
};

const renderResults = (overrides: Partial<Record<keyof typeof defaultResults, unknown>> = {}) => {
  jest.mocked(useSearchResults).mockReturnValue({ ...defaultResults, ...overrides } as never);
  const handleScopeChange = jest.fn();
  render(<SearchResults query="zine" scope="all" onScopeChange={handleScopeChange} />);
  return { handleScopeChange };
};

beforeEach(() => jest.clearAllMocks());

describe("SearchResults", () => {
  it("opens a page in the app, and the social accounts in the browser", () => {
    jest.mocked(useSearchResults).mockReturnValue(defaultResults as never);
    const { rerender } = render(<SearchResults query="workflows" scope="all" onScopeChange={jest.fn()} />);
    fireEvent.press(screen.getByRole("button", { name: "Workflows" }));
    expect(mockPush).toHaveBeenLastCalledWith({ pathname: "/web/[page]", params: { page: "workflows" } });

    mockPush.mockClear();
    rerender(<SearchResults query="social" scope="all" onScopeChange={jest.fn()} />);
    fireEvent.press(screen.getByRole("button", { name: "Social accounts" }));
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://example.com/settings/social_connections");
    expect(mockPush).not.toHaveBeenCalled();
  });

  it("opens the editor for a product, the details for a sale, and the content for a purchase", () => {
    renderResults();

    fireEvent.press(screen.getByRole("button", { name: "Zine layout guide" }));
    expect(mockPush).toHaveBeenLastCalledWith({
      pathname: "/edit-product",
      params: { permalink: "zine", name: "Zine layout guide" },
    });

    fireEvent.press(screen.getByText("ada@example.com"));
    expect(mockSaleDetailModal).toHaveBeenLastCalledWith(expect.objectContaining({ saleId: "sale-1" }));

    fireEvent.press(screen.getByText("Zine paper samples"));
    expect(mockPush).toHaveBeenLastCalledWith({
      pathname: "/purchase/[token]",
      params: { token: "token-1", urlRedirectExternalId: "redirect-1" },
    });
  });

  it("offers the full list only for sections with more results than the preview", () => {
    const { handleScopeChange } = renderResults();

    fireEvent.press(screen.getByText("See all 12"));

    expect(handleScopeChange).toHaveBeenCalledWith("products");
    expect(screen.queryByText("See all 1")).toBeNull();
  });

  it("says when nothing matches", () => {
    renderResults({ sections: [] });

    expect(screen.getByText("No results for “zine”")).toBeTruthy();
  });

  it("offers a retry when the search failed", () => {
    const retry = jest.fn();
    renderResults({ sections: [], hasFailed: true, retry });

    expect(screen.queryByText("No results for “zine”")).toBeNull();
    fireEvent.press(screen.getByText("Retry"));
    expect(retry).toHaveBeenCalledTimes(1);
  });

  it("keeps the results that did load when another section failed", () => {
    renderResults({ hasFailed: true });

    expect(screen.getByText("Zine paper samples")).toBeTruthy();
    expect(screen.getByText("Some results couldn't be loaded.")).toBeTruthy();
  });
});
