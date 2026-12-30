import { buildSalesPath, useSales } from "@/components/sales/use-sales";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { renderHook, waitFor } from "@testing-library/react-native";
import React from "react";

const mockRequestAPI = jest.fn();
const mockLogout = jest.fn();
jest.mock("@/lib/request", () => ({
  requestAPI: (...args: unknown[]) => mockRequestAPI(...args),
  UnauthorizedError: class extends Error {
    constructor(message?: string) {
      super(message);
      this.name = "UnauthorizedError";
    }
  },
}));

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({ accessToken: "test-token", logout: mockLogout, isLoading: false }),
}));

jest.mock("@/lib/assert", () => ({
  assertDefined: <T>(value: T) => value,
}));

const makeResponse = () => ({
  success: true,
  purchases: [{ id: "sale-1" }],
  pagination: { count: 1, page: 1, pages: 1, next: null },
});

const createWrapper = () => {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false, gcTime: 0 } } });
  const Wrapper = ({ children }: { children: React.ReactNode }) =>
    React.createElement(QueryClientProvider, { client: queryClient }, children);
  Wrapper.displayName = "Wrapper";
  return Wrapper;
};

describe("buildSalesPath", () => {
  it("builds the path without a query", () => {
    expect(buildSalesPath(1, "")).toBe("mobile/sales.json?page=1");
  });

  it("encodes the query parameter", () => {
    expect(buildSalesPath(2, "buyer@example.com")).toBe("mobile/sales.json?page=2&query=buyer%40example.com");
  });
});

describe("useSales", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  it("fetches every sale when there is no search text", async () => {
    mockRequestAPI.mockResolvedValue(makeResponse());
    const { result } = renderHook(() => useSales(""), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.sales).toHaveLength(1));
    expect(mockRequestAPI).toHaveBeenCalledWith("mobile/sales.json?page=1", expect.anything());
  });

  it("sends the search text and reports how many sales match", async () => {
    mockRequestAPI.mockResolvedValue({
      ...makeResponse(),
      pagination: { count: 42, page: 1, pages: 3, next: 2 },
    });
    const { result } = renderHook(() => useSales("widget"), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.sales).toHaveLength(1));
    expect(mockRequestAPI).toHaveBeenCalledWith(
      expect.stringContaining("query=widget"),
      expect.objectContaining({ accessToken: "test-token" }),
    );
    expect(result.current.totalCount).toBe(42);
  });

  it("does not fetch while disabled", () => {
    renderHook(() => useSales("widget", false), { wrapper: createWrapper() });
    expect(mockRequestAPI).not.toHaveBeenCalled();
  });
});
