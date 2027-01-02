import fs from "node:fs";
import http from "node:http";
import path from "node:path";

const build = path.join(import.meta.dirname, "../../dist");
const contentTypes = {
  ".css": "text/css",
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
};

const purchase = {
  name: "A field guide to moss",
  creator_name: "Ada Green",
  purchase_id: "1",
  purchased_at: "2026-12-01T12:00:00Z",
  purchase_email: "buyer@example.com",
  url_redirect_external_id: "1",
  url_redirect_token: "1",
  file_data: [],
};

const answers = {
  "/v2/user": { user: { name: "Bo Brown", email: "buyer@example.com" } },
  "/mobile/analytics/products.json": { products: [] },
  "/mobile/installments/1": {
    installment: {
      name: "Moss in winter",
      message: `<p>It stays green under the snow.</p>
        <p><a href="/terms">More about moss</a></p>
        <p><a href="/moss.zip">Pictures of moss</a></p>
        <p id="origin"></p>
        <script>document.getElementById("origin").textContent = "My origin is " + window.origin;</script>`,
      creator_name: purchase.creator_name,
      published_at: purchase.purchased_at,
      url_redirect_external_id: "1",
    },
  },
  "/mobile/purchases/search": {
    purchases: [purchase],
    sellers: [{ id: "1", name: purchase.creator_name, purchases_count: 1 }],
    meta: { pagination: { count: 1, items: 24, page: 1, pages: 1, next: null, last: 1 } },
  },
  "/mobile/url_redirects/get_url_redirect_attributes/1": { product: purchase },
};

const csrfToken = "token-of-this-page";

const isSignedIn = (request) => request.headers.cookie === "signed_in=yes";

const answerApi = (request, response, pathname) => {
  response.setHeader("Access-Control-Allow-Origin", request.headers.origin ?? "*");
  response.setHeader("Access-Control-Allow-Credentials", "true");
  response.setHeader("Access-Control-Allow-Headers", "Content-Type");
  response.setHeader("Content-Type", "application/json");
  if (request.method === "OPTIONS") return response.end();
  if (!isSignedIn(request)) return response.writeHead(401).end("{}");
  const answer = answers[pathname];
  response.writeHead(answer ? 200 : 404).end(JSON.stringify(answer ?? {}));
};

const answerSite = (request, response, pathname) => {
  const isPageOfGumroad =
    request.headers["sec-fetch-dest"] === "iframe" || (pathname === "/login" && !isSignedIn(request));
  if (isPageOfGumroad) return response.end("A page of gumroad.com");
  if (pathname === "/moss.zip") return response.writeHead(200, { "Content-Disposition": "attachment" }).end();
  if (pathname === "/users/session_info") {
    response.setHeader("Content-Type", "application/json");
    return response.end(JSON.stringify({ success: true, is_signed_in: isSignedIn(request) }));
  }
  if (pathname === "/logout") {
    if (request.method === "DELETE" && request.headers["x-csrf-token"] === csrfToken)
      response.setHeader("Set-Cookie", "signed_in=no; Domain=gumroad.localhost; Path=/");
    return response.writeHead(302, { Location: "/" }).end();
  }
  const asked = path.join(build, pathname);
  const isFile = fs.statSync(asked, { throwIfNoEntry: false })?.isFile();
  response.setHeader(
    "Content-Type",
    contentTypes[isFile ? path.extname(asked) : ".html"] ?? "application/octet-stream",
  );
  if (isFile) return fs.createReadStream(asked).pipe(response);
  const page = fs.readFileSync(path.join(build, "index.html"), "utf8");
  response.end(page.replace("</head>", `<meta name="csrf-token" content="${csrfToken}"></head>`));
};

http
  .createServer((request, response) => {
    const { hostname, pathname } = new URL(request.url, `http://${request.headers.host}`);
    const answer = hostname.startsWith("api.") ? answerApi : answerSite;
    answer(request, response, pathname);
  })
  .listen(process.env.PORT, "localhost");
