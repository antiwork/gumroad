export const buildOverlayCodeToCopy = ({
  scriptBaseUrl,
  productUrl,
  isWanted,
  buttonText,
}: {
  scriptBaseUrl: string;
  productUrl: string;
  isWanted: boolean;
  buttonText: string;
}) => {
  let code = `<script src="${scriptBaseUrl}/js/gumroad.js"></script>\n`;
  code += `<a class="gumroad-button" href="${productUrl}"${isWanted ? ' data-gumroad-overlay-checkout="true"' : ""}>`;
  code += buttonText || "Buy on";
  code += "</a>";

  return code;
};

export const buildEmbedCodeToCopy = ({ scriptBaseUrl, productUrl }: { scriptBaseUrl: string; productUrl: string }) => {
  let code = `<script src="${scriptBaseUrl}/js/gumroad-embed.js"></script>\n`;
  code += `<div class="gumroad-product-embed"><a href="${productUrl}">`;
  code += "Loading...";
  code += "</a></div>";

  return code;
};

export const buildCheckoutCodeToCopy = ({
  scriptBaseUrl,
  checkoutUrl,
}: {
  scriptBaseUrl: string;
  checkoutUrl: string;
}) =>
  [
    `<script src="${scriptBaseUrl}/js/gumroad.js"></script>`,
    `<gumroad-checkout product="${checkoutUrl}">`,
    `  <a href="${checkoutUrl}">Buy</a>`,
    "</gumroad-checkout>",
  ].join("\n");

export const permalinkFromProductUrl = (productUrl: string): string => {
  try {
    const segments = new URL(productUrl).pathname.split("/").filter(Boolean);
    return segments[segments.length - 1] ?? "";
  } catch {
    return "";
  }
};

export const buildAnalyticsCodeToCopy = ({
  scriptBaseUrl,
  productUrl,
  analyticsScriptToken,
}: {
  scriptBaseUrl: string;
  productUrl: string;
  analyticsScriptToken: string;
}) => {
  const permalink = permalinkFromProductUrl(productUrl);
  const params = new URLSearchParams({ id: permalink, token: analyticsScriptToken });
  return `<script async referrerpolicy="origin" src="${scriptBaseUrl}/js/gumroad-analytics.js?${params.toString()}"></script>`;
};
