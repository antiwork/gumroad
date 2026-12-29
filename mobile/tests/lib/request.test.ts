import {
  InvalidResponseError,
  request,
  REQUEST_TIMEOUT_MS,
  RequestError,
  ServerError,
  StaleResponseError,
  UnauthorizedError,
} from "@/lib/request";

const mockFetch = jest.fn();
global.fetch = mockFetch;

jest.mock("@/lib/env", () => ({
  env: {
    EXPO_PUBLIC_MOBILE_TOKEN: "test-token",
    EXPO_PUBLIC_GUMROAD_API_URL: "https://api.example.com",
  },
}));

beforeEach(() => {
  jest.clearAllMocks();
  jest.useFakeTimers();
});

afterEach(() => {
  jest.useRealTimers();
});

/** Minimal stand-in for Response#headers — only content-type is read by the code under test. */
const headers = (contentType: string) => ({
  get: (name: string) => (name.toLowerCase() === "content-type" ? contentType : null),
});

const jsonResponse = (data: unknown, status = 200) =>
  Promise.resolve({
    ok: status >= 200 && status < 300,
    status,
    headers: headers("application/json; charset=utf-8"),
    json: () => Promise.resolve(data),
    text: () => Promise.resolve(JSON.stringify(data)),
  });

/** Returns a fetch mock that blocks until the signal is aborted, then rejects like real fetch. */
const hangingFetch = () =>
  jest.fn(
    (_url: string, init?: RequestInit) =>
      new Promise((_resolve, reject) => {
        init?.signal?.addEventListener("abort", () => {
          reject(new DOMException("The operation was aborted.", "AbortError"));
        });
      }),
  );

describe("request", () => {
  it("returns data on success", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({ id: 1 }));
    const result = await request("https://api.example.com/test");
    expect(result).toEqual({ id: 1 });
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  it("shares no cookies with the web pages the app opens", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({ id: 1 }));
    await request("https://api.example.com/test");
    expect(mockFetch.mock.calls[0][1]).toMatchObject({ credentials: "omit" });
  });

  it("throws StaleResponseError when the response body's blob was purged (app suspended)", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: true,
        status: 200,
        json: () => Promise.reject(new Error("Unable to resolve data for blob: 8e39a7c2-1f4b-4b6e-9a70-000000000000")),
        text: () => Promise.resolve(""),
      }),
    );
    await expect(request("https://api.example.com/test")).rejects.toThrow(StaleResponseError);
  });

  it("leaves non-blob body read failures untouched", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: true,
        status: 200,
        json: () => Promise.reject(new TypeError("Network request failed")),
        text: () => Promise.resolve(""),
      }),
    );
    await expect(request("https://api.example.com/test")).rejects.toThrow(TypeError);
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  const htmlOk = () =>
    Promise.resolve({
      ok: true,
      status: 200,
      headers: headers("text/html; charset=utf-8"),
      json: () => Promise.reject(new SyntaxError("JSON Parse error: Unexpected character: <")),
      text: () => Promise.resolve("<html><body>Please sign in to the network</body></html>"),
    });

  it("throws InvalidResponseError instead of a raw SyntaxError when a 2xx body is not JSON", async () => {
    mockFetch.mockReturnValueOnce(htmlOk()).mockReturnValueOnce(htmlOk());
    const pending = request("https://api.example.com/test").catch((e) => e);
    await jest.advanceTimersByTimeAsync(2_000);
    const thrown = (await pending) as InvalidResponseError;
    expect(thrown).toBeInstanceOf(InvalidResponseError);
    expect(thrown).not.toBeInstanceOf(SyntaxError);
    expect(thrown.statusCode).toBe(200);
    expect(thrown.message).toBe("Request failed: 200 non-JSON response body");
    expect(thrown.message).not.toContain("Please sign in");
    expect(mockFetch).toHaveBeenCalledTimes(2);
  });

  it("retries a GET once after a non-JSON 2xx and returns the second response", async () => {
    mockFetch.mockReturnValueOnce(htmlOk()).mockReturnValueOnce(jsonResponse({ id: 9 }));
    const promise = request("https://api.example.com/test");
    await jest.advanceTimersByTimeAsync(2_000);
    await expect(promise).resolves.toEqual({ id: 9 });
    expect(mockFetch).toHaveBeenCalledTimes(2);
  });

  it("does not retry non-GET requests after a non-JSON 2xx", async () => {
    mockFetch.mockReturnValueOnce(htmlOk());
    await expect(request("https://api.example.com/test", { method: "POST" })).rejects.toThrow(InvalidResponseError);
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  it("throws UnauthorizedError on 401", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({}, 401));
    await expect(request("https://api.example.com/test")).rejects.toThrow(UnauthorizedError);
  });

  // React Native's fetch is the whatwg-fetch polyfill, which never sets `redirected` on a
  // Response — it only sets `url`, from the XHR's responseURL. These mocks therefore leave
  // `redirected` out, matching what the app actually receives at runtime.
  it("throws UnauthorizedError when the API redirects an unauthenticated request to /login (404)", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 404,
        url: "https://api.example.com/login",
        headers: headers("text/html; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("Not Found"),
      }),
    );
    await expect(request("https://api.example.com/v2/things")).rejects.toThrow(UnauthorizedError);
  });

  it("throws UnauthorizedError when a redirect to /login returns a 200 login page", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: true,
        status: 200,
        url: "https://api.example.com/login",
        headers: headers("text/html; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("<html>Log in</html>"),
      }),
    );
    await expect(request("https://api.example.com/v2/things")).rejects.toThrow(UnauthorizedError);
  });

  it("does not treat a direct JSON 404 from /login as unauthorized", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 404,
        url: "https://api.example.com/login",
        headers: headers("application/json; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("Not Found"),
      }),
    );
    await expect(request("https://api.example.com/login")).rejects.toThrow("Request failed: 404 Not found");
  });

  // Android reports the requested URL as the responseURL even after following a redirect, so the
  // redirect check above can never fire there. An HTML body is what identifies the same condition
  // without needing the final URL: the API answers a genuinely missing endpoint with JSON.
  it("throws UnauthorizedError on an HTML 404 even when the response was not redirected", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 404,
        url: "https://api.example.com/v2/things",
        headers: headers("text/html; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("<html>The page you were looking for doesn't exist.</html>"),
      }),
    );
    await expect(request("https://api.example.com/v2/things")).rejects.toThrow(UnauthorizedError);
  });

  // A refresh POST arriving as a GET (the redirect downgrades the method) is answered by the web
  // host's HTML 404, and must end the session rather than surface "404 Not found" to the screen.
  it("throws UnauthorizedError when a token refresh POST comes back as an HTML 404", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 404,
        url: "https://example.com/oauth/token",
        headers: headers("text/html; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("<html>The page you were looking for doesn't exist.</html>"),
      }),
    );
    await expect(
      request("https://example.com/oauth/token", { method: "POST", data: { grant_type: "refresh_token" } }),
    ).rejects.toThrow(UnauthorizedError);
  });

  it("still throws the generic 404 error for a JSON 404 from the API", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 404,
        url: "https://api.example.com/test",
        headers: headers("application/json; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve("Not Found"),
      }),
    );
    await expect(request("https://api.example.com/test")).rejects.toThrow("Request failed: 404 Not found");
  });

  it("throws a clean error on 403 without leaking the response body", async () => {
    const xmlBody = '<?xml version="1.0" encoding="UTF-8"?><Error><Code>AccessDenied</Code></Error>';
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 403,
        headers: headers("application/xml"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve(xmlBody),
      }),
    );
    await expect(request("https://api.example.com/test")).rejects.toThrow("Request failed: 403 Access denied");
  });

  it("keeps the server's JSON message on a 403 without changing the error text", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 403,
        headers: headers("application/json; charset=utf-8"),
        json: () => Promise.resolve({ success: false, message: "Please confirm your email address first." }),
        text: () =>
          Promise.resolve(JSON.stringify({ success: false, message: "Please confirm your email address first." })),
      }),
    );
    const error = (await request("https://api.example.com/test").catch((e) => e)) as RequestError;
    expect(error).toBeInstanceOf(RequestError);
    expect(error.statusCode).toBe(403);
    expect(error.message).toBe("Request failed: 403 Access denied");
    expect(error.serverMessage).toBe("Please confirm your email address first.");
  });

  it("leaves serverMessage empty when a 403 body is not JSON", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 403,
        headers: headers("text/html"),
        json: () => Promise.reject(new SyntaxError("Unexpected token <")),
        text: () => Promise.resolve("<html>denied</html>"),
      }),
    );
    const error = (await request("https://api.example.com/test").catch((e) => e)) as RequestError;
    expect(error.statusCode).toBe(403);
    expect(error.serverMessage).toBeUndefined();
  });

  it("still throws the 403 error when the response body never arrives", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 403,
        headers: headers("application/json"),
        json: () => new Promise(() => {}),
        text: () => new Promise(() => {}),
      }),
    );
    const promise = request("https://api.example.com/test").catch((e) => e);
    await jest.advanceTimersByTimeAsync(REQUEST_TIMEOUT_MS);
    const error = (await promise) as RequestError;
    expect(error).toBeInstanceOf(RequestError);
    expect(error.statusCode).toBe(403);
    expect(error.serverMessage).toBeUndefined();
  });

  it("keeps the server's message when a 403 body arrives slowly", async () => {
    const body = JSON.stringify({ success: false, message: "Please confirm your email address first." });
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 403,
        headers: headers("application/json"),
        json: () => Promise.resolve(JSON.parse(body)),
        text: () => new Promise((resolve) => setTimeout(() => resolve(body), 10_000)),
      }),
    );
    const promise = request("https://api.example.com/test").catch((e) => e);
    await jest.advanceTimersByTimeAsync(10_000);
    const error = (await promise) as RequestError;
    expect(error.statusCode).toBe(403);
    expect(error.serverMessage).toBe("Please confirm your email address first.");
  });

  it("gives up on a stalled 429 body after five seconds and still throws the 429 error", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 429,
        headers: headers("application/json"),
        json: () => Promise.resolve({}),
        text: () => new Promise(() => {}),
      }),
    );
    const promise = request("https://api.example.com/test", { method: "POST" }).catch((e) => e);
    await jest.advanceTimersByTimeAsync(5_000);
    const error = (await promise) as RequestError;
    expect(error).toBeInstanceOf(RequestError);
    expect(error.statusCode).toBe(429);
    expect(error.retryAfterSeconds).toBeUndefined();
  });

  it("still throws the 403 error when reading the response body fails", async () => {
    mockFetch.mockReturnValueOnce(
      Promise.resolve({
        ok: false,
        status: 403,
        headers: headers("application/json"),
        json: () => Promise.reject(new Error("read failed")),
        text: () => Promise.reject(new Error("read failed")),
      }),
    );
    const error = (await request("https://api.example.com/test").catch((e) => e)) as RequestError;
    expect(error).toBeInstanceOf(RequestError);
    expect(error.statusCode).toBe(403);
  });

  it("keeps the retry delay and message from a 429 JSON body", async () => {
    mockFetch.mockReturnValueOnce(
      jsonResponse({ success: false, status: "throttled", retry_after: 42, message: "Please wait." }, 429),
    );
    const error = (await request("https://api.example.com/test", { method: "POST" }).catch((e) => e)) as RequestError;
    expect(error).toBeInstanceOf(RequestError);
    expect(error.statusCode).toBe(429);
    expect(error.retryAfterSeconds).toBe(42);
    expect(error.serverMessage).toBe("Please wait.");
  });

  it("ignores a retry delay that is not a number", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({ retry_after: "soon" }, 429));
    const error = (await request("https://api.example.com/test", { method: "POST" }).catch((e) => e)) as RequestError;
    expect(error.statusCode).toBe(429);
    expect(error.retryAfterSeconds).toBeUndefined();
  });

  it("throws a clean error on 404 without leaking the response body", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({}, 404));
    await expect(request("https://api.example.com/test")).rejects.toThrow("Request failed: 404 Not found");
  });

  it("retries a GET once after a transient 5xx and returns the second response", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({ error: "gateway" }, 504)).mockReturnValueOnce(jsonResponse({ id: 7 }));
    const promise = request("https://api.example.com/test");
    await jest.advanceTimersByTimeAsync(2_000);
    await expect(promise).resolves.toEqual({ id: 7 });
    expect(mockFetch).toHaveBeenCalledTimes(2);
  });

  it("does not retry after a transient 5xx when the caller aborts during the wait", async () => {
    const externalController = new AbortController();
    mockFetch.mockReturnValueOnce(jsonResponse({ error: "gateway" }, 504));
    const promise = request("https://api.example.com/test", { signal: externalController.signal }).catch((e) => e);
    // Let the first attempt fail and the retry wait begin, then abort mid-wait.
    await jest.advanceTimersByTimeAsync(1_000);
    externalController.abort();
    await jest.advanceTimersByTimeAsync(2_000);
    const error = await promise;
    expect((error as DOMException).name).toBe("AbortError");
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  it("does not retry after a transient 5xx when the caller aborted before the failure surfaced", async () => {
    const externalController = new AbortController();
    externalController.abort();
    mockFetch.mockReturnValueOnce(jsonResponse({ error: "gateway" }, 504));
    await expect(request("https://api.example.com/test", { signal: externalController.signal })).rejects.toThrow(
      "Request failed: 504",
    );
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  it("does not retry non-GET requests on 5xx", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({ error: "gateway" }, 504));
    await expect(request("https://api.example.com/test", { method: "POST" })).rejects.toThrow(ServerError);
    expect(mockFetch).toHaveBeenCalledTimes(1);
  });

  it("throws ServerError on 5xx responses", async () => {
    mockFetch.mockReturnValueOnce(jsonResponse({ error: "bad" }, 500));
    const thrown = (await request("https://api.example.com/test").catch((e) => e)) as ServerError;
    expect(thrown).toBeInstanceOf(ServerError);
    expect(thrown.statusCode).toBe(500);
    expect(thrown.message).toBe("Request failed: 500");
  });

  it("throws ServerError on 502 with HTML body without including the body in the message", async () => {
    const cloudflareHtml = "<html><body>Ran out of time — we weren't able to render the page in time</body></html>";
    const badGateway = () =>
      Promise.resolve({
        ok: false,
        status: 502,
        headers: headers("text/html; charset=utf-8"),
        json: () => Promise.resolve({}),
        text: () => Promise.resolve(cloudflareHtml),
      });
    // 502 is transient-class, so the GET is retried once — serve the failure twice.
    mockFetch.mockReturnValueOnce(badGateway()).mockReturnValueOnce(badGateway());
    const pending = request("https://api.example.com/test").catch((e) => e);
    await jest.advanceTimersByTimeAsync(2_000);
    const thrown = (await pending) as ServerError;
    expect(thrown).toBeInstanceOf(ServerError);
    expect(thrown.statusCode).toBe(502);
    expect(thrown.message).toBe("Request failed: 502");
    expect(thrown.message).not.toContain("Ran out of time");
  });

  it("aborts the request after 30s timeout", async () => {
    const mock = hangingFetch();
    mockFetch.mockImplementation(mock);

    const promise = request("https://api.example.com/test").catch((e) => e);

    await jest.advanceTimersByTimeAsync(30_000);

    const error = await promise;
    expect(error).toBeInstanceOf(DOMException);
    expect((error as DOMException).name).toBe("AbortError");
  });

  it("respects an external abort signal", async () => {
    const externalController = new AbortController();
    const mock = hangingFetch();
    mockFetch.mockImplementation(mock);

    const promise = request("https://api.example.com/test", { signal: externalController.signal });

    externalController.abort();

    await expect(promise).rejects.toThrow("aborted");
  });
});
