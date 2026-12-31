import { cast } from "$app/utils/cast";
import { assertResponseError, RateLimitError, request } from "$app/utils/request";

import { showAlert } from "$app/components/server-components/Alert";

// Resolves to whether it is gone, and tells the seller why when it isn't.
export const removeFromBundle = async (what: "file" | "text", url: string, data: Record<string, string> = {}) => {
  const unconfirmedMessage = `We couldn't confirm the ${what} was removed. Refresh the page to check.`;
  try {
    const response = await request({ method: "POST", accept: "json", url, data });
    const json = cast<{ success?: boolean; error_message?: string; error?: string }>(
      await response.json().catch(() => ({})),
    );
    if (response.ok && json.success === true) return true;
    // JSON refusals (Pundit's uses `error`) precede any write or follow its rollback; anything else is unconfirmed.
    const refusal = response.ok ? null : (json.error_message ?? json.error ?? null);
    showAlert(refusal ?? unconfirmedMessage, "error");
  } catch (e) {
    assertResponseError(e);
    // request() throws on 5xx and lost connections, which can follow a committed deletion; a 429 is refused up front.
    showAlert(e instanceof RateLimitError ? e.message : unconfirmedMessage, "error");
  }
  return false;
};
