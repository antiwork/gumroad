import { useInstallment } from "@/components/library/use-purchases";
import { isNotFoundError } from "@/lib/request";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { renderHook, waitFor } from "@testing-library/react-native";
import React from "react";

const mockRefreshToken = jest.fn();
jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({
    accessToken: "expired-token",
    refreshToken: mockRefreshToken,
    logout: jest.fn(),
    getActiveAccountId: () => "account-1",
  }),
}));

jest.mock("@/lib/env", () => ({
  env: {
    EXPO_PUBLIC_MOBILE_TOKEN: "test-mobile-token",
    EXPO_PUBLIC_GUMROAD_API_URL: "https://api.example.com",
  },
}));

const mockFetch = jest.fn();
global.fetch = mockFetch as unknown as typeof fetch;

const jsonResponse = (data: unknown, status = 200) => ({
  ok: status >= 200 && status < 300,
  status,
  headers: new Headers({ "content-type": "application/json" }),
  json: () => Promise.resolve(data),
  text: () => Promise.resolve(JSON.stringify(data)),
});

const renderUseInstallment = (params: Parameters<typeof useInstallment>[1]) => {
  const queryClient = new QueryClient({ defaultOptions: { queries: { gcTime: 0 } } });
  return renderHook(() => useInstallment("post-1", params), {
    wrapper: ({ children }: { children: React.ReactNode }) => (
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    ),
  });
};

describe("useInstallment", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  it("asks only once when the server answers that the person can't open the post", async () => {
    mockFetch.mockResolvedValue(jsonResponse({ success: false, message: "Could not find installment" }, 404));

    const { result } = renderUseInstallment({ purchaseId: "purchase-1" });

    await waitFor(() => expect(result.current.isError).toBe(true));
    expect(isNotFoundError(result.current.error)).toBe(true);
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  it("renews an expired session and returns the post", async () => {
    mockFetch
      .mockResolvedValueOnce(jsonResponse({}, 401))
      .mockResolvedValueOnce(jsonResponse({ success: true, installment: { name: "Lesson 1" } }));
    mockRefreshToken.mockResolvedValueOnce("fresh-token");

    const { result } = renderUseInstallment({ subscriptionId: "subscription-1" });

    await waitFor(() => expect(result.current.data).toEqual({ name: "Lesson 1" }));
    const [url, options] = mockFetch.mock.calls[1];
    expect(url).toContain("/mobile/installments/post-1?subscription_id=subscription-1");
    expect(options.headers.Authorization).toBe("Bearer fresh-token");
  });
});
