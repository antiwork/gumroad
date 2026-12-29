import * as Sentry from "@sentry/react-native";
import { act, renderHook, waitFor } from "@testing-library/react-native";
import * as AuthSession from "expo-auth-session";
import React from "react";
import { Alert } from "react-native";

import { AuthProvider, useAuth } from "@/lib/auth-context";
import { request } from "@/lib/request";
import * as SecureStore from "expo-secure-store";

jest.mock("expo-auth-session");
jest.mock("expo-secure-store", () => ({
  getItemAsync: jest.fn().mockResolvedValue(null),
  setItemAsync: jest.fn().mockResolvedValue(true),
  deleteItemAsync: jest.fn().mockResolvedValue(undefined),
  AFTER_FIRST_UNLOCK: "after_first_unlock_sentinel",
}));
jest.mock("expo-web-browser", () => ({
  maybeCompleteAuthSession: jest.fn(),
}));
jest.mock("expo-router", () => ({
  useRouter: () => ({ replace: jest.fn(), canDismiss: () => false }),
}));
jest.mock("@/lib/request", () => {
  class RequestError extends Error {
    statusCode: number;
    constructor(statusCode: number, message: string) {
      super(message);
      this.name = "RequestError";
      this.statusCode = statusCode;
    }
  }
  return {
    request: jest.fn(),
    RequestError,
    isInvalidGrantError: (error: unknown) =>
      error instanceof RequestError && error.statusCode === 400 && error.message.includes('"invalid_grant"'),
    UnauthorizedError: class UnauthorizedError extends Error {
      constructor(message: string) {
        super(message);
        this.name = "UnauthorizedError";
      }
    },
    SessionExpiredError: class SessionExpiredError extends Error {
      constructor(message: string) {
        super(message);
        this.name = "SessionExpiredError";
      }
    },
    KeychainUnavailableError: class KeychainUnavailableError extends Error {
      constructor() {
        super("Keychain unavailable");
        this.name = "KeychainUnavailableError";
      }
    },
  };
});
jest.mock("@/lib/query-client", () => ({
  queryClient: { clear: jest.fn() },
}));

const mockUseAuthRequest = AuthSession.useAuthRequest as jest.Mock;
const mockMakeRedirectUri = AuthSession.makeRedirectUri as jest.Mock;
const mockRequest = request as jest.Mock;
const mockGetItemAsync = SecureStore.getItemAsync as jest.Mock;
const mockSetItemAsync = SecureStore.setItemAsync as jest.Mock;
const mockDeleteItemAsync = SecureStore.deleteItemAsync as jest.Mock;

beforeEach(() => {
  jest.clearAllMocks();
  mockMakeRedirectUri.mockReturnValue("gumroadmobile://redirect");
  mockGetItemAsync.mockResolvedValue(null);
  mockSetItemAsync.mockResolvedValue(true);
  mockDeleteItemAsync.mockResolvedValue(undefined);
});

const renderWithProvider = (response: AuthSession.AuthSessionResult | null) => {
  mockUseAuthRequest.mockReturnValue([{ codeVerifier: "test-verifier" }, response, jest.fn()]);

  return renderHook(() => useAuth(), {
    wrapper: ({ children }: { children: React.ReactNode }) => <AuthProvider>{children}</AuthProvider>,
  });
};

describe("AuthProvider handleAuthResponse", () => {
  it("does not report access_denied errors to Sentry", async () => {
    renderWithProvider({
      type: "error",
      errorCode: "access_denied",
      error: {
        code: "access_denied",
        message: "The resource owner or authorization server denied the request.",
      } as unknown as AuthSession.AuthError,
      params: {},
      authentication: null,
      url: "",
    });

    await waitFor(() => {
      expect(Sentry.captureException).not.toHaveBeenCalled();
    });
  });

  it("reports other OAuth errors to Sentry", async () => {
    const serverError = { code: "server_error", message: "Something went wrong" } as unknown as AuthSession.AuthError;

    renderWithProvider({
      type: "error",
      errorCode: "server_error",
      error: serverError,
      params: {},
      authentication: null,
      url: "",
    });

    await waitFor(() => {
      expect(Sentry.captureException).toHaveBeenCalledWith(serverError);
    });
  });

  it("does not report invalid_grant during the code exchange to Sentry", async () => {
    const { RequestError } = jest.requireMock("@/lib/request");
    mockRequest.mockRejectedValue(new RequestError(400, 'Request failed: 400 {"error":"invalid_grant"}'));

    const { result } = renderWithProvider({
      type: "success",
      errorCode: null,
      error: null,
      params: { code: "auth-code" },
      authentication: null,
      url: "",
    });

    await waitFor(() => expect(result.current.isLoading).toBe(false));
    expect(mockRequest).toHaveBeenCalled();
    expect(Sentry.captureException).not.toHaveBeenCalled();
  });

  it("reports unexpected code-exchange failures to Sentry", async () => {
    const exchangeError = new Error("Network error");
    mockRequest.mockRejectedValue(exchangeError);

    const { result } = renderWithProvider({
      type: "success",
      errorCode: null,
      error: null,
      params: { code: "auth-code" },
      authentication: null,
      url: "",
    });

    await waitFor(() => expect(result.current.isLoading).toBe(false));
    expect(Sentry.captureException).toHaveBeenCalledWith(exchangeError);
  });
});

describe("fetchCreatorStatus Sentry reporting", () => {
  it("does not report UnauthorizedError to Sentry", async () => {
    const { UnauthorizedError } = jest.requireMock("@/lib/request");
    mockGetItemAsync.mockResolvedValue("stored-token");
    mockRequest.mockRejectedValue(new UnauthorizedError("Unauthorized"));

    renderWithProvider(null);

    await waitFor(() => {
      expect(mockRequest).toHaveBeenCalled();
    });

    expect(Sentry.captureException).not.toHaveBeenCalled();
  });

  it("reports non-401 errors to Sentry", async () => {
    const networkError = new Error("Network error");
    mockGetItemAsync.mockResolvedValue("stored-token");
    mockRequest.mockRejectedValue(networkError);

    renderWithProvider(null);

    await waitFor(() => {
      expect(Sentry.captureException).toHaveBeenCalledWith(networkError);
    });
  });
});

describe("creator status on launch", () => {
  it("leaves isCreator unknown (null) when the creator probe fails, instead of marking the user a non-creator", async () => {
    mockGetItemAsync.mockResolvedValue("stored-token");
    mockRequest.mockRejectedValue(new Error("Request failed: 200 non-JSON response body"));

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    expect(mockRequest).toHaveBeenCalled();
    expect(result.current.isCreator).toBeNull();
  });

  it("marks the user a non-creator only when the probe succeeds with no products", async () => {
    mockGetItemAsync.mockResolvedValue("stored-token");
    mockRequest.mockResolvedValue({ products: [] });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    expect(result.current.isCreator).toBe(false);
  });

  it("marks the user a creator when the probe returns products", async () => {
    mockGetItemAsync.mockResolvedValue("stored-token");
    mockRequest.mockResolvedValue({ products: [{ id: "product-id" }] });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    expect(result.current.isCreator).toBe(true);
  });
});

describe("refreshCreatorStatus", () => {
  const storedTokens = (key: string) =>
    key === "gumroad_access_token"
      ? Promise.resolve("stored-access")
      : key === "gumroad_refresh_token"
        ? Promise.resolve("stored-refresh")
        : Promise.resolve(null);

  it("refreshes the access token before rechecking creator status after an unauthorized response", async () => {
    const { UnauthorizedError } = jest.requireMock("@/lib/request");
    mockGetItemAsync.mockImplementation(storedTokens);
    mockRequest
      .mockResolvedValueOnce({ products: [] })
      .mockRejectedValueOnce(new UnauthorizedError("Unauthorized"))
      .mockResolvedValueOnce({ access_token: "new-access", refresh_token: "new-refresh" })
      .mockResolvedValueOnce({ products: [{ id: "product-id" }] });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await act(async () => {
      await result.current.refreshCreatorStatus();
    });

    expect(result.current.isCreator).toBe(true);
    expect(mockRequest).toHaveBeenNthCalledWith(
      3,
      expect.stringContaining("/oauth/token"),
      expect.objectContaining({ method: "POST" }),
    );
    expect(mockRequest).toHaveBeenNthCalledWith(
      4,
      expect.stringContaining("/mobile/analytics/products.json"),
      expect.objectContaining({ headers: { Authorization: "Bearer new-access" } }),
    );
  });

  it("retries a transient creator-status probe before leaving the user in the non-creator state", async () => {
    mockGetItemAsync.mockImplementation(storedTokens);
    mockRequest
      .mockResolvedValueOnce({ products: [] })
      .mockRejectedValueOnce(new Error("Network error"))
      .mockResolvedValueOnce({ products: [{ id: "product-id" }] });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await act(async () => {
      await result.current.refreshCreatorStatus();
    });

    expect(result.current.isCreator).toBe(true);
    expect(Sentry.captureException).not.toHaveBeenCalled();
  });

  it("resolves an unknown creator status once the probe succeeds", async () => {
    mockGetItemAsync.mockImplementation(storedTokens);
    mockRequest.mockRejectedValueOnce(new Error("Request failed: 200 non-JSON response body"));

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));
    expect(result.current.isCreator).toBeNull();

    mockRequest.mockResolvedValueOnce({ products: [{ id: "product-id" }] });
    await act(async () => {
      await result.current.refreshCreatorStatus();
    });

    expect(result.current.isCreator).toBe(true);
  });
});

describe("refreshToken", () => {
  const refreshTokenStored = (key: string) =>
    key === "gumroad_refresh_token" ? Promise.resolve("stored-refresh") : Promise.resolve(null);

  it("returns the new access token on success", async () => {
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    const newToken = await result.current.refreshToken();
    expect(newToken).toBe("new-access");
  });

  it("stores the new tokens with AFTER_FIRST_UNLOCK accessibility", async () => {
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await result.current.refreshToken();
    expect(mockSetItemAsync).toHaveBeenCalledWith(
      "gumroad_access_token",
      "new-access",
      expect.objectContaining({ keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK }),
    );
  });

  it("throws SessionExpiredError when there is no stored refresh token", async () => {
    mockGetItemAsync.mockResolvedValue(null);

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    const { SessionExpiredError } = jest.requireMock("@/lib/request");
    await expect(result.current.refreshToken()).rejects.toBeInstanceOf(SessionExpiredError);
  });

  it("throws SessionExpiredError when the server rejects the refresh token (invalid_grant)", async () => {
    const { RequestError, SessionExpiredError } = jest.requireMock("@/lib/request");
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    mockRequest.mockRejectedValue(new RequestError(400, 'Request failed: 400 {"error":"invalid_grant"}'));

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.toBeInstanceOf(SessionExpiredError);
  });

  it("rethrows other 400 responses from the token endpoint unchanged", async () => {
    const { RequestError, SessionExpiredError } = jest.requireMock("@/lib/request");
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    const otherError = new RequestError(400, 'Request failed: 400 {"error":"invalid_request"}');
    mockRequest.mockRejectedValue(otherError);

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.toBe(otherError);
    await expect(result.current.refreshToken()).rejects.not.toBeInstanceOf(SessionExpiredError);
  });

  it("does NOT call logout when refresh fails (caller decides)", async () => {
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    mockRequest.mockRejectedValue(new Error("Network error"));

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.toThrow("Network error");
    expect(mockDeleteItemAsync).not.toHaveBeenCalledWith("gumroad_access_token");
    expect(mockDeleteItemAsync).not.toHaveBeenCalledWith("gumroad_refresh_token");
  });

  it("dedupes concurrent calls into a single network request", async () => {
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    let resolveRequest: (value: { access_token: string; refresh_token: string }) => void = () => {};
    mockRequest.mockReturnValue(
      new Promise((r) => {
        resolveRequest = r;
      }),
    );

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    const p1 = result.current.refreshToken();
    const p2 = result.current.refreshToken();
    const p3 = result.current.refreshToken();

    resolveRequest({ access_token: "new-access", refresh_token: "new-refresh" });

    const [t1, t2, t3] = await Promise.all([p1, p2, p3]);
    expect(t1).toBe("new-access");
    expect(t2).toBe("new-access");
    expect(t3).toBe("new-access");

    const refreshCalls = mockRequest.mock.calls.filter(([url]) => String(url).includes("/oauth/token"));
    expect(refreshCalls).toHaveLength(1);
  });

  it("allows a second refresh after the first completes", async () => {
    mockGetItemAsync.mockImplementation(refreshTokenStored);
    mockRequest
      .mockResolvedValueOnce({ access_token: "first-access", refresh_token: "first-refresh" })
      .mockResolvedValueOnce({ access_token: "second-access", refresh_token: "second-refresh" });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    const first = await result.current.refreshToken();
    const second = await result.current.refreshToken();
    expect(first).toBe("first-access");
    expect(second).toBe("second-access");
  });
});

describe("refreshToken keychain-unavailable handling", () => {
  const { KeychainUnavailableError } = jest.requireMock("@/lib/request");

  it("throws KeychainUnavailableError when reading the refresh token hits 'User interaction is not allowed'", async () => {
    mockGetItemAsync.mockImplementation((key: string) =>
      key === "gumroad_refresh_token"
        ? Promise.reject(new Error("User interaction is not allowed"))
        : Promise.resolve(null),
    );

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.toBeInstanceOf(KeychainUnavailableError);
  });

  it("throws KeychainUnavailableError when reading the refresh token hits 'No keychain is available'", async () => {
    mockGetItemAsync.mockImplementation((key: string) =>
      key === "gumroad_refresh_token" ? Promise.reject(new Error("No keychain is available")) : Promise.resolve(null),
    );

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.toBeInstanceOf(KeychainUnavailableError);
  });

  it("does NOT translate keychain errors from storeTokens write (server has already rotated)", async () => {
    mockGetItemAsync.mockImplementation((key: string) =>
      key === "gumroad_refresh_token" ? Promise.resolve("stored-refresh") : Promise.resolve(null),
    );
    mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });
    mockSetItemAsync.mockRejectedValue(new Error("User interaction is not allowed"));

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.not.toBeInstanceOf(KeychainUnavailableError);
    await expect(result.current.refreshToken()).rejects.toThrow("User interaction is not allowed");
  });

  it("does NOT translate unrelated errors into KeychainUnavailableError", async () => {
    mockGetItemAsync.mockImplementation((key: string) =>
      key === "gumroad_refresh_token" ? Promise.resolve("stored-refresh") : Promise.resolve(null),
    );
    mockRequest.mockRejectedValue(new Error("Network error"));

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.not.toBeInstanceOf(KeychainUnavailableError);
    await expect(result.current.refreshToken()).rejects.toThrow("Network error");
  });

  it("clears the in-flight ref after a keychain-unavailable failure so the next call retries fresh", async () => {
    let callCount = 0;
    mockGetItemAsync.mockImplementation((key: string) => {
      if (key !== "gumroad_refresh_token") return Promise.resolve(null);
      callCount++;
      return callCount === 1
        ? Promise.reject(new Error("User interaction is not allowed"))
        : Promise.resolve("stored-refresh");
    });
    mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

    const { result } = renderWithProvider(null);
    await waitFor(() => expect(result.current.isLoading).toBe(false));

    await expect(result.current.refreshToken()).rejects.toBeInstanceOf(KeychainUnavailableError);

    const newToken = await result.current.refreshToken();
    expect(newToken).toBe("new-access");
  });
});

describe("storeTokens ACL", () => {
  const renderForSuccessfulOAuth = () =>
    renderWithProvider({
      type: "success",
      params: { code: "auth-code" },
      authentication: null,
      errorCode: null,
      url: "",
    } as unknown as AuthSession.AuthSessionResult);

  it("deletes existing tokens before setting so the new ACL takes effect", async () => {
    mockGetItemAsync.mockResolvedValue(null);
    mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

    renderForSuccessfulOAuth();

    await waitFor(() => {
      expect(mockSetItemAsync).toHaveBeenCalledWith(
        "gumroad_access_token",
        "new-access",
        expect.objectContaining({ keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK }),
      );
    });

    const deleteOrder = mockDeleteItemAsync.mock.invocationCallOrder;
    const setOrder = mockSetItemAsync.mock.invocationCallOrder;
    expect(deleteOrder[0]).toBeLessThan(setOrder[0]);
  });

  it("stores the refresh token with AFTER_FIRST_UNLOCK too", async () => {
    mockGetItemAsync.mockResolvedValue(null);
    mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

    renderForSuccessfulOAuth();

    await waitFor(() => {
      expect(mockSetItemAsync).toHaveBeenCalledWith(
        "gumroad_refresh_token",
        "new-refresh",
        expect.objectContaining({ keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK }),
      );
    });
  });
});

describe("token storage failures", () => {
  const keystoreError = new Error(
    "An error occurred when writing to key: 'gumroad_access_token' under keychain: 'key_v1'. Caused by: Keystore key generation failed",
  );
  let store: Map<string, string>;

  const failWritesTo = (failingKey: string) =>
    mockSetItemAsync.mockImplementation(async (key: string, value: string) => {
      if (key === failingKey) throw keystoreError;
      store.set(key, value);
    });

  const failWritesAndCleanupTo = (failingKey: string) => {
    let writeFailed = false;
    mockSetItemAsync.mockImplementation(async (key: string, value: string) => {
      if (key === failingKey) {
        writeFailed = true;
        throw keystoreError;
      }
      store.set(key, value);
    });
    mockDeleteItemAsync.mockImplementation(async (key: string) => {
      if (writeFailed) throw new Error(`Could not delete ${key}`);
      store.delete(key);
    });
  };

  const renderForSuccessfulOAuth = () =>
    renderWithProvider({
      type: "success",
      params: { code: "auth-code" },
      authentication: null,
      errorCode: null,
      url: "",
    } as unknown as AuthSession.AuthSessionResult);

  beforeEach(() => {
    store = new Map();
    mockGetItemAsync.mockImplementation(async (key: string) => store.get(key) ?? null);
    mockSetItemAsync.mockImplementation(async (key: string, value: string) => {
      store.set(key, value);
    });
    mockDeleteItemAsync.mockImplementation(async (key: string) => {
      store.delete(key);
    });
    jest.spyOn(Alert, "alert").mockImplementation(() => {});
  });

  it.each(["gumroad_access_token", "gumroad_refresh_token"])(
    "keeps the user signed out across a restart and reports the failure when writing %s after sign-in fails",
    async (failingKey) => {
      failWritesTo(failingKey);
      mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

      const { result, unmount } = renderForSuccessfulOAuth();
      await waitFor(() => expect(Alert.alert).toHaveBeenCalled());
      await waitFor(() => expect(result.current.isLoading).toBe(false));

      expect(result.current.isAuthenticated).toBe(false);
      expect(store.size).toBe(0);
      expect(Sentry.captureException).toHaveBeenCalledWith(keystoreError, {
        tags: { auth_path: "token_storage_failed" },
      });
      expect(Alert.alert).toHaveBeenCalledWith(
        "Couldn't save your sign-in",
        "Tap Sign in with Gumroad to try again. If it keeps happening, restart your phone and try once more.",
      );
      expect(mockRequest).toHaveBeenCalledTimes(1);

      unmount();
      const { result: restarted } = renderWithProvider(null);
      await waitFor(() => expect(restarted.current.isLoading).toBe(false));
      expect(restarted.current.isAuthenticated).toBe(false);
    },
  );

  it.each(["gumroad_access_token", "gumroad_refresh_token"])(
    "rejects the refresh and leaves no stored tokens behind when writing %s fails",
    async (failingKey) => {
      store.set("gumroad_access_token", "old-access");
      store.set("gumroad_refresh_token", "old-refresh");
      mockRequest.mockResolvedValueOnce({ products: [] });

      const { result, unmount } = renderWithProvider(null);
      await waitFor(() => expect(result.current.isLoading).toBe(false));
      expect(result.current.accessToken).toBe("old-access");

      failWritesTo(failingKey);
      mockRequest.mockResolvedValueOnce({ access_token: "new-access", refresh_token: "new-refresh" });
      await expect(result.current.refreshToken()).rejects.toBe(keystoreError);

      expect(store.size).toBe(0);
      expect(result.current.accessToken).toBe("old-access");

      unmount();
      const { result: restarted } = renderWithProvider(null);
      await waitFor(() => expect(restarted.current.isLoading).toBe(false));
      expect(restarted.current.isAuthenticated).toBe(false);
    },
  );

  describe("when the cleanup deletes also fail", () => {
    it("reports the original write error and still shows the alert after sign-in", async () => {
      failWritesAndCleanupTo("gumroad_refresh_token");
      mockRequest.mockResolvedValue({ access_token: "new-access", refresh_token: "new-refresh" });

      const { result } = renderForSuccessfulOAuth();
      await waitFor(() => expect(Alert.alert).toHaveBeenCalled());
      await waitFor(() => expect(result.current.isLoading).toBe(false));

      expect(result.current.isAuthenticated).toBe(false);
      expect(Sentry.captureException).toHaveBeenCalledTimes(1);
      expect(Sentry.captureException).toHaveBeenCalledWith(keystoreError, {
        tags: { auth_path: "token_storage_failed" },
      });
      expect(Alert.alert).toHaveBeenCalledWith(
        "Couldn't save your sign-in",
        "Tap Sign in with Gumroad to try again. If it keeps happening, restart your phone and try once more.",
      );
    });

    it("rejects the refresh with the original write error", async () => {
      store.set("gumroad_access_token", "old-access");
      store.set("gumroad_refresh_token", "old-refresh");
      mockRequest.mockResolvedValueOnce({ products: [] });

      const { result } = renderWithProvider(null);
      await waitFor(() => expect(result.current.isLoading).toBe(false));

      failWritesAndCleanupTo("gumroad_refresh_token");
      mockRequest.mockResolvedValueOnce({ access_token: "new-access", refresh_token: "new-refresh" });
      await expect(result.current.refreshToken()).rejects.toBe(keystoreError);
      expect(result.current.accessToken).toBe("old-access");
    });
  });
});
