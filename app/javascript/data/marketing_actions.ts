import { cast } from "$app/utils/cast";
import { isRecord, isString } from "$app/utils/guards";
import { request, ResponseError } from "$app/utils/request";

export type MarketingAction = {
  id: string;
  channel: string;
  // Every status the API can return: the state machine's states, plus `blocked` for a
  // channel whose gate the seller has not cleared yet.
  status: "recommended" | "approved" | "queued" | "posted" | "failed" | "cancelled" | "blocked";
  copy: string;
  post_text: string;
  link_url: string | null;
  // Instagram only: the cover the post will carry.
  image_url: string | null;
  // Proves which text, account and image the seller reviewed; the server refuses a stale one.
  confirmation_token: string;
  external_url: string | null;
  error_code: string | null;
  approved_at: string | null;
  posted_at: string | null;
};

export type MarketingChannel = {
  channel: string;
  label: string;
  live: boolean;
  connected?: boolean;
  handle?: string | null;
  connect_path?: string;
  intent_url?: string;
  // Instagram only: a post there needs an image, taken from the product's cover.
  has_image?: boolean;
  action?: MarketingAction;
  // The email channel prepares a draft instead of posting, so the card shows either the
  // reason the seller cannot email yet or the draft's state and reach.
  eligible?: boolean;
  blocked_reason?: string | null;
  requirements?: { sales_cents_total: number; min_sales_cents_required: number };
  // A count is null when the server withheld it: a behavior-filtered segment below the floor.
  counts?: {
    customers: number | null;
    followers: number | null;
    affiliates: number | null;
    total: number | null;
  };
  // The seller deleted the draft we made, which is the only way to decline this channel.
  declined?: boolean;
  draft?: MarketingEmailDraft | null;
};

export type MarketingEmailDraft = {
  id: string;
  subject: string;
  state:
    | "draft"
    | "scheduled"
    | "published"
    | "sending"
    | "waiting"
    | "incomplete"
    | "expired"
    | "abandoned"
    | "stopped"
    | "too_few_recipients"
    | "sent";
  edit_url: string;
};

type ErrorResponse = { success: false; error: string };

const isErrorResponse = (json: unknown): json is ErrorResponse =>
  isRecord(json) && json.success === false && isString(json.error);

const parse = async <T>(response: Response, assert: (json: unknown) => T): Promise<T> => {
  const json: unknown = await response.json();
  if (!response.ok) {
    const error = isErrorResponse(json) ? json.error : undefined;
    throw new ResponseError(error);
  }
  return assert(json);
};

export const fetchMarketingRecommendations = async (productId: string, channel?: string) => {
  const response = await request({
    url: Routes.product_marketing_actions_path(productId, "json", channel ? { channel } : {}),
    method: "GET",
    accept: "json",
  });
  return parse(response, (json) => cast<{ channels: MarketingChannel[] }>(json)).then((r) => r.channels);
};

// Opens a new post on a channel whose last post is finished.
export const startMarketingAction = async (productId: string, channel: string) => {
  const response = await request({
    url: Routes.product_marketing_actions_path(productId, "json"),
    method: "POST",
    accept: "json",
    data: { channel },
  });
  return parse(response, (json) => cast<{ channel: MarketingChannel }>(json)).then((r) => r.channel);
};

export const approveMarketingAction = async (
  productId: string,
  id: string,
  confirmationToken: string,
  copy?: string,
) => {
  const response = await request({
    url: Routes.approve_product_marketing_action_path(productId, id, "json"),
    method: "POST",
    accept: "json",
    data: { confirmation_token: confirmationToken, ...(copy === undefined ? {} : { copy }) },
  });
  return parse(response, (json) => cast<MarketingAction>(json));
};

export const executeMarketingAction = async (productId: string, id: string, confirmationToken: string) => {
  const response = await request({
    url: Routes.execute_product_marketing_action_path(productId, id, "json"),
    method: "POST",
    accept: "json",
    data: { confirmation_token: confirmationToken },
  });
  return parse(response, (json) =>
    cast<{
      action: MarketingAction;
      intent_url: string | null;
      connect_path: string | null;
      edit_url?: string | null;
    }>(json),
  );
};

export const cancelMarketingAction = async (productId: string, id: string) => {
  const response = await request({
    url: Routes.cancel_product_marketing_action_path(productId, id, "json"),
    method: "POST",
    accept: "json",
    data: {},
  });
  return parse(response, (json) => cast<MarketingAction>(json));
};
