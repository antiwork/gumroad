import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { BraintreePaymentTokenError, prepareBraintreePaymentMethodData } from "$app/data/braintree_payment_method_data";
import { request } from "$app/utils/request";

vi.mock("$app/utils/request", () => ({
  request: vi.fn(),
}));

const requestMock = vi.mocked(request);

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

describe("prepareBraintreePaymentMethodData", () => {
  beforeEach(() => {
    requestMock.mockReset();
    vi.stubGlobal("Routes", {
      generate_braintree_transient_customer_token_path: () => "/braintree/transient_customer_token",
    });
  });
  afterEach(() => vi.unstubAllGlobals());

  it("builds the reusable PayPal params from the transient customer store key", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ transient_customer_store_key: "store-key-1" }));

    await expect(
      prepareBraintreePaymentMethodData({ braintreeNonce: "nonce-success", deviceData: "device-data" }),
    ).resolves.toEqual({
      status: "success",
      type: "paypal-braintree",
      reusable: true,
      braintree_transient_customer_store_key: "store-key-1",
      braintree_device_data: "device-data",
    });
    expect(requestMock).toHaveBeenCalledWith({
      method: "POST",
      url: "/braintree/transient_customer_token",
      accept: "json",
      data: { braintree_nonce: "nonce-success" },
    });
  });

  it("reuses the cached token for a nonce it has already tokenized", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ transient_customer_store_key: "store-key-cached" }));

    await prepareBraintreePaymentMethodData({ braintreeNonce: "nonce-cached", deviceData: null });
    await prepareBraintreePaymentMethodData({ braintreeNonce: "nonce-cached", deviceData: "device-data" });

    expect(requestMock).toHaveBeenCalledTimes(1);
  });

  it("throws a BraintreePaymentTokenError with the server's message when the token is refused", async () => {
    const errorBody = { error: "Please check your card information, we couldn't verify it." };
    requestMock.mockResolvedValueOnce(jsonResponse(errorBody)).mockResolvedValueOnce(jsonResponse(errorBody));

    await expect(
      prepareBraintreePaymentMethodData({ braintreeNonce: "nonce-refused", deviceData: null }),
    ).rejects.toThrow(new BraintreePaymentTokenError("Please check your card information, we couldn't verify it."));
    // A failed token is not cached, so the next attempt asks the server again.
    await expect(
      prepareBraintreePaymentMethodData({ braintreeNonce: "nonce-refused", deviceData: null }),
    ).rejects.toBeInstanceOf(BraintreePaymentTokenError);
    expect(requestMock).toHaveBeenCalledTimes(2);
  });

  it("throws a BraintreePaymentTokenError with a generic message when the token request fails", async () => {
    requestMock.mockResolvedValueOnce(jsonResponse({ error: "Unauthorized" }, 401));

    await expect(
      prepareBraintreePaymentMethodData({ braintreeNonce: "nonce-http-error", deviceData: null }),
    ).rejects.toThrow(new BraintreePaymentTokenError("Something went wrong."));
  });
});
