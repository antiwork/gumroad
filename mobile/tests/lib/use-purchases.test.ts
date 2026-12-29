import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, renderHook, waitFor } from "@testing-library/react-native";
import React from "react";
import * as Sentry from "@sentry/react-native";

import { usePurchase, usePurchases, useSellers } from "@/components/library/use-purchases";

const captureEvent = Sentry.captureEvent as jest.Mock;

const mockRequestAPI = jest.fn();
jest.mock("@/lib/request", () => ({
  requestAPI: (...args: unknown[]) => mockRequestAPI(...args),
  UnauthorizedError: class extends Error {
    constructor(message: string) {
      super(message);
      this.name = "UnauthorizedError";
    }
  },
}));

const mockLogout = jest.fn();
jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({ accessToken: "test-token", logout: mockLogout, isLoading: false }),
}));

jest.mock("@/lib/assert", () => ({
  assertDefined: <T>(value: T) => value,
}));

const createWrapper = () => {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, gcTime: 0 } },
  });
  return ({ children }: { children: React.ReactNode }) =>
    React.createElement(QueryClientProvider, { client: queryClient }, children);
};

const makeSearchResponse = (
  purchases: { name: string; url_redirect_token: string; url_redirect_external_id?: string }[],
  options: {
    next?: number | null;
    count?: number;
    sellers?: { id: string; name: string; purchases_count: number }[];
  } = {},
) => ({
  success: true,
  user_id: "user-1",
  purchases: purchases.map((p) => ({
    creator_name: "Creator",
    creator_username: "creator",
    creator_profile_picture_url: "https://example.com/pic.jpg",
    thumbnail_url: null,
    purchase_email: "test@example.com",
    ...p,
  })),
  sellers: options.sellers ?? [],
  meta: {
    pagination: {
      count: options.count ?? purchases.length,
      items: 24,
      page: 1,
      pages: 1,
      prev: null,
      next: options.next ?? null,
      last: 1,
    },
  },
});

describe("usePurchases", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  it("fetches from the search endpoint", async () => {
    mockRequestAPI.mockResolvedValue(makeSearchResponse([{ name: "Product 1", url_redirect_token: "tok1" }]));
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.purchases).toHaveLength(1));

    expect(mockRequestAPI).toHaveBeenCalledWith(
      expect.stringContaining("mobile/purchases/search"),
      expect.objectContaining({ accessToken: "test-token" }),
    );
  });

  it("passes filter params to the API", async () => {
    mockRequestAPI.mockResolvedValue(makeSearchResponse([]));
    const filters = { q: "test", seller: ["abc"], archived: true as const, order: "date-asc" as const };
    const { result } = renderHook(() => usePurchases(filters), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    const url = mockRequestAPI.mock.calls[0][0] as string;
    expect(url).toContain("q=test");
    expect(url).toContain("seller%5B%5D=abc");
    expect(url).toContain("archived=true");
    expect(url).toContain("order=date-asc");
  });

  it("does not fetch while disabled", () => {
    renderHook(() => usePurchases({ q: "test" }, { enabled: false }), { wrapper: createWrapper() });
    expect(mockRequestAPI).not.toHaveBeenCalled();
  });

  it("uses meta.pagination.next for next page detection", async () => {
    mockRequestAPI.mockResolvedValue(
      makeSearchResponse([{ name: "P1", url_redirect_token: "t1" }], { next: 2, count: 48 }),
    );
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.hasNextPage).toBe(true));
  });

  it("has no next page when pagination.next is null", async () => {
    mockRequestAPI.mockResolvedValue(makeSearchResponse([{ name: "P1", url_redirect_token: "t1" }], { next: null }));
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.purchases).toHaveLength(1));
    expect(result.current.hasNextPage).toBe(false);
  });

  it("exposes sellers from the response", async () => {
    const sellers = [
      { id: "s1", name: "Alice", purchases_count: 3 },
      { id: "s2", name: "Bob", purchases_count: 1 },
    ];
    mockRequestAPI.mockResolvedValue(makeSearchResponse([{ name: "P1", url_redirect_token: "t1" }], { sellers }));
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.sellers).toHaveLength(2));
    expect(result.current.sellers).toEqual(sellers);
  });

  it("exposes totalCount from pagination metadata", async () => {
    mockRequestAPI.mockResolvedValue(makeSearchResponse([{ name: "P1", url_redirect_token: "t1" }], { count: 42 }));
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.totalCount).toBe(42));
  });

  it("drops the previous filter's purchases when the new filter's request fails", async () => {
    mockRequestAPI.mockResolvedValueOnce(makeSearchResponse([{ name: "Old", url_redirect_token: "old" }]));
    const { result, rerender } = renderHook(({ query }: { query: string }) => usePurchases({ q: query }), {
      wrapper: createWrapper(),
      initialProps: { query: "" },
    });
    await waitFor(() => expect(result.current.purchases).toHaveLength(1));

    mockRequestAPI.mockRejectedValueOnce(new Error("Aborted"));
    rerender({ query: "new" });

    await waitFor(() => expect(result.current.error).toBeTruthy());
    expect(result.current.purchases).toHaveLength(0);
  });
});

describe("usePurchases library load failure reporting", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  const abortError = () => Object.assign(new Error("Aborted"), { name: "AbortError" });

  it("reports a sanitized event when the library load fails", async () => {
    mockRequestAPI.mockRejectedValue(abortError());
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });

    await waitFor(() => expect(result.current.isError).toBe(true));
    await waitFor(() => expect(captureEvent).toHaveBeenCalled());

    const event = captureEvent.mock.calls[0][0];
    expect(event.message).toBe("library_load_failed");
    expect(event.tags).toMatchObject({
      library_load_failed: "true",
      reason: "abort",
      endpoint: "mobile/purchases/search",
    });
    expect(event.extra.failure_count).toBe(1);
  });

  it("does not report when the library loads", async () => {
    mockRequestAPI.mockResolvedValue(makeSearchResponse([{ name: "P1", url_redirect_token: "t1" }]));
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });

    await waitFor(() => expect(result.current.purchases).toHaveLength(1));
    expect(captureEvent).not.toHaveBeenCalled();
  });

  it("stays silent for the sellers query so one failure reports once", async () => {
    mockRequestAPI.mockRejectedValue(abortError());
    const { result } = renderHook(() => useSellers(), { wrapper: createWrapper() });

    await waitFor(() => expect(result.current).toBeDefined());
    await waitFor(() => expect(mockRequestAPI).toHaveBeenCalled());
    expect(captureEvent).not.toHaveBeenCalled();
  });

  it("does not report a next-page failure as a library load failure", async () => {
    mockRequestAPI.mockResolvedValueOnce(makeSearchResponse([{ name: "P1", url_redirect_token: "t1" }], { next: 2 }));
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });
    await waitFor(() => expect(result.current.purchases).toHaveLength(1));

    mockRequestAPI.mockRejectedValueOnce(abortError());
    await act(async () => {
      await result.current.fetchNextPage().catch(() => {});
    });

    await waitFor(() => expect(result.current.isFetchNextPageError).toBe(true));
    expect(captureEvent).not.toHaveBeenCalled();
  });

  it("does not report when the caller opts out", async () => {
    mockRequestAPI.mockRejectedValue(abortError());
    const { result } = renderHook(() => usePurchases({}, { reportLoadFailure: false }), {
      wrapper: createWrapper(),
    });

    await waitFor(() => expect(result.current.isError).toBe(true));
    expect(captureEvent).not.toHaveBeenCalled();
  });
});

describe("usePurchases unconfirmed email", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  const unconfirmedError = () =>
    Object.assign(new Error("Request failed: 403 Access denied"), {
      name: "RequestError",
      statusCode: 403,
      serverMessage: "Please confirm your email address before you can see your purchases.",
    });

  const createRetryingWrapper = () => {
    const queryClient = new QueryClient({ defaultOptions: { queries: { gcTime: 0, retry: 2, retryDelay: 1 } } });
    const RetryingWrapper = ({ children }: { children: React.ReactNode }) =>
      React.createElement(QueryClientProvider, { client: queryClient }, children);
    return RetryingWrapper;
  };

  it("does not report the expected 403 to Sentry", async () => {
    mockRequestAPI.mockRejectedValue(unconfirmedError());
    const { result } = renderHook(() => usePurchases(), { wrapper: createWrapper() });

    await waitFor(() => expect(result.current.isError).toBe(true));
    expect(captureEvent).not.toHaveBeenCalled();
  });

  it("does not retry the expected 403", async () => {
    mockRequestAPI.mockRejectedValue(unconfirmedError());
    const { result } = renderHook(() => usePurchases(), { wrapper: createRetryingWrapper() });

    await waitFor(() => expect(result.current.isError).toBe(true));
    expect(mockRequestAPI).toHaveBeenCalledTimes(1);
  });

  it("still retries and reports other failures", async () => {
    mockRequestAPI.mockRejectedValue(new Error("Aborted"));
    const { result } = renderHook(() => usePurchases(), { wrapper: createRetryingWrapper() });

    await waitFor(() => expect(result.current.isError).toBe(true));
    await waitFor(() => expect(captureEvent).toHaveBeenCalled());
    expect(mockRequestAPI).toHaveBeenCalledTimes(3);
  });

  it("still retries and reports a 403 without the confirm-your-email message", async () => {
    const forbidden = Object.assign(new Error("Request failed: 403 Access denied"), {
      name: "RequestError",
      statusCode: 403,
    });
    mockRequestAPI.mockRejectedValue(forbidden);
    const { result } = renderHook(() => usePurchases(), { wrapper: createRetryingWrapper() });

    await waitFor(() => expect(result.current.isError).toBe(true));
    await waitFor(() => expect(captureEvent).toHaveBeenCalled());
    expect(mockRequestAPI).toHaveBeenCalledTimes(3);
  });
});

describe("usePurchase", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  it("returns cached data initially", async () => {
    mockRequestAPI.mockResolvedValue(
      makeSearchResponse([
        { name: "Product A", url_redirect_token: "tok-a", url_redirect_external_id: "ext-a" },
        { name: "Product B", url_redirect_token: "tok-b", url_redirect_external_id: "ext-b" },
      ]),
    );
    const wrapper = createWrapper();
    const { result: purchasesResult } = renderHook(() => usePurchases(), { wrapper });
    await waitFor(() => expect(purchasesResult.current.purchases).toHaveLength(2));

    const { result } = renderHook(() => usePurchase("ext-b"), { wrapper });
    expect(result.current?.name).toBe("Product B");
  });

  it("fetches fresh data from the detail endpoint", async () => {
    mockRequestAPI
      .mockResolvedValueOnce(
        makeSearchResponse([{ name: "Product A", url_redirect_token: "tok-a", url_redirect_external_id: "ext-a" }]),
      )
      .mockResolvedValueOnce({
        success: true,
        product: {
          name: "Product A (updated)",
          url_redirect_token: "tok-a",
          url_redirect_external_id: "ext-a",
          creator_name: "Creator",
          creator_username: "creator",
          creator_profile_picture_url: "https://example.com/pic.jpg",
          thumbnail_url: null,
          purchase_email: "test@example.com",
        },
        purchase_valid: true,
      });

    const wrapper = createWrapper();
    const { result: purchasesResult } = renderHook(() => usePurchases(), { wrapper });
    await waitFor(() => expect(purchasesResult.current.purchases).toHaveLength(1));

    const { result } = renderHook(() => usePurchase("ext-a"), { wrapper });
    await waitFor(() => expect(result.current?.name).toBe("Product A (updated)"));

    expect(mockRequestAPI).toHaveBeenCalledWith(
      expect.stringContaining("mobile/url_redirects/get_url_redirect_attributes/ext-a"),
      expect.objectContaining({ accessToken: "test-token" }),
    );
  });

  it("fetches from the detail endpoint when no cache (direct navigation)", async () => {
    mockRequestAPI.mockResolvedValue({
      success: true,
      product: {
        name: "Product Y",
        url_redirect_token: "tok-y",
        url_redirect_external_id: "ext-y",
        creator_name: "Creator",
        creator_username: "creator",
        creator_profile_picture_url: "https://example.com/pic.jpg",
        thumbnail_url: null,
        purchase_email: "test@example.com",
      },
      purchase_valid: true,
    });

    const wrapper = createWrapper();
    const { result } = renderHook(() => usePurchase("ext-y"), { wrapper });
    await waitFor(() => expect(result.current?.name).toBe("Product Y"));

    expect(mockRequestAPI).toHaveBeenCalledWith(
      expect.stringContaining("mobile/url_redirects/get_url_redirect_attributes/ext-y"),
      expect.objectContaining({ accessToken: "test-token" }),
    );
  });

  it("returns undefined when detail endpoint fails", async () => {
    mockRequestAPI.mockRejectedValue(new Error("Not found"));
    const wrapper = createWrapper();
    const { result } = renderHook(() => usePurchase("nonexistent"), { wrapper });
    await waitFor(() => expect(mockRequestAPI).toHaveBeenCalled());
    expect(result.current).toBeUndefined();
  });
});
