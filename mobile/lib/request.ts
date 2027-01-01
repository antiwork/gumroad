import { env } from "@/lib/env";
import * as Sentry from "@sentry/react-native";
import { useQuery, UseQueryOptions } from "@tanstack/react-query";
import { Platform } from "react-native";
import { assertDefined } from "./assert";
import { useAuth } from "./auth-context";
export class UnauthorizedError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "UnauthorizedError";
  }
}

export class SessionExpiredError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SessionExpiredError";
  }
}

export class KeychainUnavailableError extends Error {
  constructor() {
    super("Keychain unavailable");
    this.name = "KeychainUnavailableError";
  }
}

export class ServerError extends Error {
  statusCode: number;
  constructor(statusCode: number, message: string) {
    super(message);
    this.name = "ServerError";
    this.statusCode = statusCode;
  }
}

export class RequestError extends Error {
  statusCode: number;
  serverMessage?: string;
  retryAfterSeconds?: number;
  constructor(statusCode: number, message: string, serverMessage?: string, retryAfterSeconds?: number) {
    super(message);
    this.name = "RequestError";
    this.statusCode = statusCode;
    this.serverMessage = serverMessage;
    this.retryAfterSeconds = retryAfterSeconds;
  }
}

// The server answered with a success status, but the body was not JSON. Every endpoint this app
// talks to answers in JSON, so this means something between the app and the API (a captive
// portal, a firewall page, an edge error page served with a 200) replaced the response. The
// request itself is fine to repeat, so GETs get the same automatic retry as a gateway error.
export class InvalidResponseError extends Error {
  statusCode: number;
  constructor(statusCode: number, message: string) {
    super(message);
    this.name = "InvalidResponseError";
    this.statusCode = statusCode;
  }
}

// On iOS, React Native's fetch backs response bodies with native Blob storage. If the app is
// suspended between the response arriving and the body being read, iOS can purge that storage,
// and reading the body then rejects with "Unable to resolve data for blob: <uuid>". The response
// is gone for good, but the request itself is perfectly retryable — so we surface it as this
// dedicated error and let the react-query retry policy refetch instead of failing the screen.
export class StaleResponseError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "StaleResponseError";
  }
}

const STALE_BLOB_MESSAGE = "Unable to resolve data for blob";

export const isStaleBlobError = (error: unknown): boolean =>
  error instanceof Error && error.message.includes(STALE_BLOB_MESSAGE);

// Reads a response body, converting a purged-blob read failure into StaleResponseError.
const readBody = async <T>(read: () => Promise<T>): Promise<T> => {
  try {
    return await read();
  } catch (error) {
    if (isStaleBlobError(error))
      throw new StaleResponseError(
        `Response body purged while app was suspended: ${error instanceof Error ? error.message : String(error)}`,
      );
    throw error;
  }
};

// A 400 with "invalid_grant" from the OAuth token endpoint means the grant (refresh token or
// authorization code) is expired or revoked — an expected end-of-session state, not a bug.
export const isInvalidGrantError = (error: unknown): boolean =>
  error instanceof RequestError && error.statusCode === 400 && error.message.includes('"invalid_grant"');

// The Gumroad API responds to requests with an invalid or expired session by redirecting to the
// login page instead of returning 401. fetch follows that redirect transparently, and /login
// doesn't exist on the API host, so the caller ends up with a 404 for a page it never asked for.
// Detecting the redirect lets us surface the real condition (unauthorized) so the token-refresh
// path can run, instead of failing the screen with a misleading "404 Not found".
//
// The final URL comes from the underlying XHR's responseURL, which React Native reports
// differently per platform: on iOS it is the URL the redirect landed on, but on Android it is
// always the URL that was requested. So this detection works on iOS only. Note also that
// React Native's fetch is the whatwg-fetch polyfill, which never sets `redirected` on a
// Response at all, so that flag cannot be used to identify a redirect here.
const isRedirectToLogin = (requestedUrl: string, finalUrl: string | undefined): boolean => {
  if (!finalUrl) return false;
  try {
    return new URL(finalUrl).pathname === "/login" && new URL(requestedUrl).pathname !== "/login";
  } catch {
    return false;
  }
};

// Everything this app requests answers in JSON, so an HTML 404 means the request never reached
// the endpoint it asked for — it was redirected to a web page that doesn't exist on that host.
// Both known ways to lose a session land here: an API read redirected to /login, and a token
// refresh whose POST was downgraded to a GET, which /oauth/token answers with an HTML 404.
// Unlike the redirect check above this needs no knowledge of the final URL, so it works on
// Android, where the XHR responseURL is always just the URL that was requested.
const isHtmlResponse = (response: Response): boolean =>
  response.headers.get("content-type")?.toLowerCase().includes("text/html") ?? false;

const MAX_SERVER_MESSAGE_LENGTH = 200;
const THROTTLED_BODY_TIMEOUT_MS = 5_000;

const readErrorBodyWithin = async (response: Response, timeoutMs: number): Promise<string> => {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      response.text(),
      new Promise<string>((resolve) => {
        timer = setTimeout(() => resolve(""), timeoutMs);
      }),
    ]);
  } catch {
    return "";
  } finally {
    clearTimeout(timer);
  }
};

const parseErrorDetails = (text: string): { serverMessage?: string; retryAfterSeconds?: number } => {
  try {
    const body = JSON.parse(text);
    return {
      serverMessage: typeof body?.message === "string" ? body.message.slice(0, MAX_SERVER_MESSAGE_LENGTH) : undefined,
      retryAfterSeconds: typeof body?.retry_after === "number" ? body.retry_after : undefined,
    };
  } catch {
    return {};
  }
};

export const REQUEST_TIMEOUT_MS = 30_000;
const RETRY_BASE_DELAY_MS = 1_000;
const MAX_RETRY_DELAY_MS = 30_000;
const SERVER_ERROR_RETRY_DELAY_MS = 2_000;

// Gateway-class failures (502 bad gateway, 503 unavailable, 504 gateway timeout) are
// transient by nature and usually succeed on a fresh attempt. A plain 500 is excluded: it
// tends to be deterministic (a bug on one side or the other), so retrying only doubles the
// load and delays the error.
const TRANSIENT_STATUS_CODES = [502, 503, 504];

// Waits before the automatic retry, but gives up immediately if the caller aborts — a
// cancelled screen or query must never trigger a fresh network request.
const retryDelay = (ms: number, signal?: AbortSignal | null) =>
  new Promise<void>((resolve, reject) => {
    if (signal?.aborted) {
      reject(new DOMException("The operation was aborted.", "AbortError"));
      return;
    }
    const onAbort = () => {
      clearTimeout(timeoutId);
      reject(new DOMException("The operation was aborted.", "AbortError"));
    };
    const timeoutId = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    signal?.addEventListener("abort", onAbort, { once: true });
  });

export const request = async <T>(
  url: string,
  options?: RequestInit & { data?: any; skipResponseBody?: boolean },
): Promise<T> => {
  // GET requests are safe to repeat, so give them one automatic retry before surfacing the
  // error; non-GET requests are not repeated here because they may have side effects —
  // their callers decide (react-query retries queries, mutations opt in).
  const method = (options?.method ?? "GET").toUpperCase();
  try {
    return await requestOnce<T>(url, options);
  } catch (error) {
    const isTransient =
      (error instanceof ServerError && TRANSIENT_STATUS_CODES.includes(error.statusCode)) ||
      error instanceof InvalidResponseError;
    if (method === "GET" && !options?.signal?.aborted && isTransient) {
      await retryDelay(SERVER_ERROR_RETRY_DELAY_MS, options?.signal);
      return requestOnce<T>(url, options);
    }
    throw error;
  }
};

const requestOnce = async <T>(
  url: string,
  options?: RequestInit & { data?: any; skipResponseBody?: boolean },
): Promise<T> => {
  const body = options?.data ? JSON.stringify(options.data) : options?.body;

  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
  if (options?.signal) {
    if (options.signal.aborted) controller.abort();
    else options.signal.addEventListener("abort", () => controller.abort());
  }

  try {
    // Android keeps the cookies of fetch and of web pages in one store. Without "omit", a late API
    // response can put back the web session of the account that was signed in before.
    const response = await fetch(url, {
      ...options,
      credentials: Platform.OS === "web" ? "include" : "omit",
      headers: {
        "Content-Type": "application/json",
        ...options?.headers,
      },
      body,
      signal: controller.signal,
    });
    clearTimeout(timeoutId);

    const details = {
      // Including the token in the logged URL makes Sentry exclude the whole string. We can remove this when we use the public API
      url: url.replace(env.EXPO_PUBLIC_MOBILE_TOKEN, "[filtered]"),
      method: options?.method ?? "GET",
      status: response.status,
    };
    if (
      response.status === 401 ||
      isRedirectToLogin(url, response.url) ||
      (response.status === 404 && isHtmlResponse(response))
    ) {
      console.info("HTTP request", details);
      throw new UnauthorizedError("Unauthorized");
    }
    if (response.status >= 500) {
      console.info("HTTP request", { ...details, error: "Server error" });
      throw new ServerError(response.status, `Request failed: ${response.status}`);
    }
    if (!response.ok) {
      const hasErrorDetails = response.status === 403 || response.status === 429;
      const errorText =
        response.status === 404
          ? ""
          : hasErrorDetails
            ? await readErrorBodyWithin(
                response,
                response.status === 429 ? THROTTLED_BODY_TIMEOUT_MS : REQUEST_TIMEOUT_MS,
              )
            : await readBody(() => response.text());
      const { serverMessage, retryAfterSeconds } = hasErrorDetails ? parseErrorDetails(errorText) : {};
      const error =
        response.status === 403 ? "Access denied" : response.status === 404 ? "Not found" : errorText.slice(0, 10000);
      console.info("HTTP request", { ...details, error });
      throw new RequestError(
        response.status,
        `Request failed: ${response.status} ${error}`,
        serverMessage,
        retryAfterSeconds,
      );
    }
    if (options?.skipResponseBody) {
      console.info("HTTP request", details);
      return undefined as T;
    }
    try {
      const data = await readBody(() => response.json());
      console.info("HTTP request", details);
      return data;
    } catch (error) {
      if (!(error instanceof SyntaxError)) throw error;
      console.info("HTTP request", { ...details, error: "Non-JSON response body" });
      throw new InvalidResponseError(response.status, `Request failed: ${response.status} non-JSON response body`);
    }
  } finally {
    clearTimeout(timeoutId);
  }
};

export const buildApiUrl = (path: string) => {
  const url = new URL(path, env.EXPO_PUBLIC_GUMROAD_API_URL);
  if (Platform.OS !== "web") url.searchParams.append("mobile_token", env.EXPO_PUBLIC_MOBILE_TOKEN);
  return url.toString();
};

export const requestAPI = async <T>(
  path: string,
  options: RequestInit & { accessToken: string; data?: any; skipResponseBody?: boolean },
) =>
  request<T>(buildApiUrl(path), {
    ...options,
    headers: {
      ...(Platform.OS === "web" ? {} : { Authorization: `Bearer ${options?.accessToken}` }),
      ...options?.headers,
    },
  });

export const useAPIRequest = <TResponse, TData = TResponse>(
  options: Omit<UseQueryOptions<TResponse, Error, TData>, "queryFn"> & { url: string },
) => {
  const { accessToken, refreshToken, logout, getActiveAccountId } = useAuth();

  return useQuery<TResponse, Error, TData>({
    queryFn: async () => {
      const accountId = getActiveAccountId();
      try {
        return await requestAPI<TResponse>(options.url, { accessToken: assertDefined(accessToken) });
      } catch (error) {
        if (!(error instanceof UnauthorizedError)) throw error;
        let newAccessToken: string;
        try {
          newAccessToken = await refreshToken();
        } catch (refreshError) {
          if (refreshError instanceof KeychainUnavailableError) throw error;
          if (refreshError instanceof UnauthorizedError || refreshError instanceof SessionExpiredError) {
            console.warn(refreshError);
          } else {
            Sentry.captureException(refreshError, { tags: { auth_path: "refresh_failed" } });
          }
          await logout();
          throw error;
        }
        // A refresh that lost a revoked brand recovers the member's own account, so the new token can
        // belong to a different account than the one this query was started for. Retrying with it would
        // read another account's data into this view, so fail the query instead.
        if (getActiveAccountId() !== accountId) throw error;
        return await requestAPI<TResponse>(options.url, { accessToken: newAccessToken });
      }
    },
    ...options,
    retry: (failureCount, error) => {
      if (error instanceof UnauthorizedError) return false;
      if (error.name === "AbortError") return false;
      // A purged response body (app suspended mid-request) is always worth one fresh retry,
      // even for queries that opted out of retries — the data was never received at all.
      if (error instanceof StaleResponseError) return failureCount < 2;
      const callerRetry = options.retry;
      if (callerRetry === undefined) return failureCount < 2;
      if (typeof callerRetry === "boolean") return callerRetry;
      if (typeof callerRetry === "number") return failureCount < callerRetry;
      return callerRetry(failureCount, error);
    },
    retryDelay: (attemptIndex, error) => {
      if (error instanceof ServerError) {
        return Math.min(RETRY_BASE_DELAY_MS * 2 ** attemptIndex, MAX_RETRY_DELAY_MS);
      }
      const callerRetryDelay = options.retryDelay;
      if (typeof callerRetryDelay === "function") return callerRetryDelay(attemptIndex, error);
      if (typeof callerRetryDelay === "number") return callerRetryDelay;
      return Math.min(RETRY_BASE_DELAY_MS * 2 ** attemptIndex, MAX_RETRY_DELAY_MS);
    },
    enabled: !!accessToken && (options.enabled ?? true),
  });
};
