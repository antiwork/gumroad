import { Envelope, Instagram, TwitterX } from "@boxicons/react";
import * as React from "react";

import { MINIMUM_BEHAVIOR_SEGMENT_SIZE } from "$app/data/installments";
import {
  approveMarketingAction,
  cancelMarketingAction,
  executeMarketingAction,
  fetchMarketingRecommendations,
  startMarketingAction,
  type MarketingAction,
  type MarketingChannel,
} from "$app/data/marketing_actions";
import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";
import { assertResponseError, ResponseError } from "$app/utils/request";

import { Button, NavigationButton } from "$app/components/Button";
import { Modal } from "$app/components/Modal";
import { SaveThenOpenButton } from "$app/components/ProductEdit/ShareTab/SaveThenOpenButton";
import { showAlert } from "$app/components/server-components/Alert";
import { Alert } from "$app/components/ui/Alert";
import { Fieldset, FieldsetDescription, FieldsetTitle } from "$app/components/ui/Fieldset";
import { Label } from "$app/components/ui/Label";
import { Row, RowActions, RowContent, RowDetails, Rows } from "$app/components/ui/Rows";
import { Textarea } from "$app/components/ui/Textarea";

const MAX_COPY_LENGTH = 255;

const CHANNEL_ICONS: Record<string, React.ComponentType<{ className?: string }>> = {
  x: TwitterX,
  instagram: Instagram,
  email: Envelope,
};

// Blast completion records processing by the email provider, not inbox delivery.
const EMAIL_DRAFT_SUMMARY: Record<NonNullable<MarketingChannel["draft"]>["state"], (subject: string) => string> = {
  draft: () => "Launch email drafted for your saved audience.",
  scheduled: (subject) => `Your launch email about ${subject} is scheduled for your audience.`,
  published: (subject) => `Your launch post about ${subject} is published.`,
  sending: (subject) => `Your launch email about ${subject} is being processed. Check delivery details in Emails.`,
  waiting: (subject) =>
    `Your launch email about ${subject} is waiting to be processed. Check delivery details in Emails.`,
  incomplete: (subject) =>
    `Your launch email about ${subject} has not finished processing. Check delivery details in Emails.`,
  expired: (subject) =>
    `Your launch email about ${subject} never got a turn under your daily limit for large emails. You can send it now from Emails.`,
  abandoned: (subject) =>
    `A problem on our side stopped your launch email about ${subject} before it reached anyone. You can send it now from Emails.`,
  stopped: (subject) =>
    `Your launch email about ${subject} was stopped because this newsletter was retired. Check delivery details in Emails.`,
  too_few_recipients: (subject) =>
    `Your launch email about ${subject} wasn't sent because fewer than ${MINIMUM_BEHAVIOR_SEGMENT_SIZE} customers matched its filters. Check delivery details in Emails.`,
  sent: (subject) => `Email processing is complete for ${subject}. Check delivery details in Emails.`,
};

const FAILURE_MESSAGES: Record<string, string> = {
  instagram_rejected: "Instagram didn't accept it. A very tall or very wide cover image is a common reason.",
  instagram_image_not_ready: "Instagram couldn't process your cover image.",
  instagram_unavailable: "Instagram didn't respond.",
  x_credits_depleted: "Gumroad can't post to X for you right now. You can post directly on X.",
  x_rejected: "X didn't accept this post.",
  product_not_published: "This product wasn't published.",
};

const pluralize = (count: number, singular: string, plural: string) => (count === 1 ? singular : plural);

// One line, naming the product once: the card already sits on the product's own page.
const draftSummary = (counts: NonNullable<MarketingChannel["counts"]>) => {
  const { customers, followers, affiliates, total } = counts;
  if (total === null) return "Launch email drafted for the draft's saved audience. The count is hidden for privacy.";

  const people = `${total} ${pluralize(total, "person", "people")}`;
  // A withheld segment would print as "null", and showing the other segments next to the total
  // would narrow down the withheld one.
  if (customers === null || followers === null || affiliates === null)
    return `Launch email drafted for ${people} in the draft's saved audience.`;

  const segments = [
    `${customers} past ${pluralize(customers, "customer", "customers")}`,
    `${followers} ${pluralize(followers, "follower", "followers")}`,
  ];
  if (affiliates > 0) segments.push(`${affiliates} ${pluralize(affiliates, "affiliate", "affiliates")}`);
  return `Launch email drafted for ${people} (${segments.join(", ")}) in the draft's saved audience.`;
};

const formatUSD = (cents: number) =>
  formatPriceCentsWithCurrencySymbol("usd", cents, { symbolFormat: "short", noCentsIfWhole: true });

export const ShareYourLaunchCard = ({ productPermalink }: { productPermalink: string }) => (
  <Announcements key={productPermalink} productPermalink={productPermalink} />
);

const Announcements = ({ productPermalink }: { productPermalink: string }) => {
  const [channels, setChannels] = React.useState<MarketingChannel[] | null>(null);

  React.useEffect(() => {
    let current = true;
    void fetchMarketingRecommendations(productPermalink)
      .then((result) => {
        if (current) setChannels(result);
      })
      .catch((e: unknown) => {
        assertResponseError(e);
        if (current) setChannels([]);
      });
    return () => {
      current = false;
    };
  }, [productPermalink]);

  const updateChannel = (name: string, patch: Partial<MarketingChannel>) =>
    setChannels((previous) => previous?.map((item) => (item.channel === name ? { ...item, ...patch } : item)) ?? null);

  const liveChannels = channels?.filter((channel) => channel.live && channel.action) ?? [];
  if (liveChannels.length === 0) return null;

  return (
    <section className="grid gap-4">
      <header>
        <h2>Announce your product</h2>
      </header>
      <Rows role="list">
        {liveChannels.map((channel) =>
          channel.channel === "email" ? (
            <EmailRow key={channel.channel} channel={channel} />
          ) : channel.action ? (
            <SocialRow
              key={channel.channel}
              channel={channel}
              action={channel.action}
              productPermalink={productPermalink}
              onUpdate={(patch) => updateChannel(channel.channel, patch)}
            />
          ) : null,
        )}
      </Rows>
    </section>
  );
};

const ChannelRow = ({
  channel,
  status,
  actions,
  children,
}: {
  channel: MarketingChannel;
  status: React.ReactNode;
  actions?: React.ReactNode;
  children?: React.ReactNode;
}) => {
  const Icon = CHANNEL_ICONS[channel.channel];

  return (
    <Row role="listitem" aria-label={channel.label}>
      <RowContent className="items-start gap-3">
        {Icon ? <Icon className="mt-0.5 size-5 shrink-0" aria-hidden="true" /> : null}
        <div className="grid gap-1 mobile-app:gap-0.5">
          <div className="font-bold">{channel.label}</div>
          <FieldsetDescription role="status">{status}</FieldsetDescription>
        </div>
      </RowContent>
      {actions ? <RowActions className="max-sm:order-last max-sm:justify-start">{actions}</RowActions> : null}
      {children ? <RowDetails>{children}</RowDetails> : null}
    </Row>
  );
};

const EmailRow = ({ channel }: { channel: MarketingChannel }) => {
  const { counts, draft, requirements } = channel;

  if (channel.eligible === false) {
    const salesLeft = requirements && requirements.sales_cents_total < requirements.min_sales_cents_required;
    return (
      <ChannelRow
        channel={channel}
        status={
          <>
            {channel.blocked_reason}
            {salesLeft
              ? ` You're at ${formatUSD(requirements.sales_cents_total)} of ${formatUSD(requirements.min_sales_cents_required)} in sales.`
              : null}
          </>
        }
      />
    );
  }
  if (channel.declined)
    return (
      <ChannelRow
        channel={channel}
        status="You deleted the launch email for this product, so we won't create another one."
      />
    );
  if (!draft)
    return (
      <ChannelRow
        channel={channel}
        status="We couldn't prepare the draft. You can still write one yourself in Emails."
      />
    );

  return (
    <ChannelRow
      channel={channel}
      status={
        draft.state === "draft" && counts ? draftSummary(counts) : EMAIL_DRAFT_SUMMARY[draft.state](draft.subject)
      }
      actions={
        <SaveThenOpenButton href={draft.edit_url}>
          {draft.state === "draft" ? "Review the draft" : "Open in Emails"}
        </SaveThenOpenButton>
      }
    />
  );
};

// What stands between the seller and a post on this channel, with the step that clears it.
const blockerFor = (channel: MarketingChannel, action: MarketingAction, productPermalink: string) => {
  const { label, handle } = channel;
  if (!channel.connected && !handle)
    return {
      status: "Connect your account to post from here.",
      button: <NavigationButton href={channel.connect_path}>Connect</NavigationButton>,
    };
  if (
    !channel.connected ||
    action.error_code === "x_write_permission_missing" ||
    action.error_code === "instagram_publish_permission_missing"
  )
    return {
      status: `${label} isn't letting Gumroad post from @${handle}. ${
        channel.channel === "x" ? "Reconnect and select “I trust this app” on X." : "Reconnect and allow posting."
      }`,
      button: <NavigationButton href={channel.connect_path}>Reconnect</NavigationButton>,
    };
  // Instagram has no text-only posts, so without a cover there is nothing to publish.
  if (channel.has_image === false)
    return {
      status: "Instagram posts need an image. Add a cover to this product first.",
      button: <SaveThenOpenButton href={Routes.edit_link_path(productPermalink)}>Add a cover</SaveThenOpenButton>,
    };
  return null;
};

const SocialRow = ({
  channel,
  action,
  productPermalink,
  onUpdate,
}: {
  channel: MarketingChannel;
  action: MarketingAction;
  productPermalink: string;
  onUpdate: (patch: Partial<MarketingChannel>) => void;
}) => {
  const [draft, setDraft] = React.useState<string | null>(null);
  const [composing, setComposing] = React.useState(false);
  const [busy, setBusy] = React.useState(false);
  const composeButton = React.useRef<HTMLButtonElement>(null);
  const { label, handle } = channel;
  const copy = draft ?? action.copy;
  const posted = action.status === "posted";
  const failed = action.status === "failed";
  const queued = action.status === "queued";
  const unknownResult = failed && !!action.error_code?.endsWith("_post_result_unknown");
  const blocker = blockerFor(channel, action, productPermalink);

  const run = async (fn: () => Promise<void>) => {
    setBusy(true);
    try {
      await fn();
    } catch (e) {
      assertResponseError(e);
      showAlert(e.message, "error");
    } finally {
      setBusy(false);
    }
  };

  const refresh = async () => {
    for (const entry of await fetchMarketingRecommendations(productPermalink, channel.channel))
      if (entry.channel === channel.channel) onUpdate(entry);
  };

  // A finished post stays on the card until the seller confirms another, so leaving the dialog or
  // the page never hides it.
  const startAnother = async () => {
    const next = await startMarketingAction(productPermalink, channel.channel, action.id);
    if (!next.action) throw new ResponseError();
    const reviewed =
      next.handle === handle && next.action.image_url === action.image_url && next.action.link_url === action.link_url;
    return { action: next.action, reviewed };
  };

  const post = () =>
    run(async () => {
      let started: MarketingAction | null = null;
      try {
        let target = action;
        if (posted || failed) {
          const next = await startAnother();
          target = started = next.action;
          if (!next.reviewed) throw new ResponseError("The post changed. Review it and confirm again.");
        }
        const approved = await approveMarketingAction(
          productPermalink,
          target.id,
          target.confirmation_token,
          copy === target.copy ? undefined : copy,
        );
        const result = await executeMarketingAction(productPermalink, target.id, approved.confirmation_token);
        onUpdate({ action: result.action });
        if (result.action.status === "posted") {
          setDraft(null);
          showAlert(`Posted on ${label}!`, "success");
        }
      } catch (e) {
        // The review is stale or the outcome unknown; either way the server's state decides what comes next.
        // Dropping an unsent draft brings the finished post back, and the server refuses to drop a sent one.
        // Failures here keep the last known state, and the original error is the one worth showing.
        if (started) await cancelMarketingAction(productPermalink, started.id).catch(assertResponseError);
        await refresh().catch(assertResponseError);
        throw e;
      } finally {
        setComposing(false);
      }
    });

  const compose = (text: string) => (
    <Button ref={composeButton} disabled={busy} onClick={() => setComposing(true)}>
      {text}
    </Button>
  );
  const account = handle ? `@${handle}` : null;

  let status: React.ReactNode = blocker?.status ?? account;
  let actions: React.ReactNode = blocker?.button ?? compose("Write a post");
  let result: React.ReactNode = null;
  if (queued) {
    status = `Posting${account ? ` from ${account}` : ""}. This can take a couple of minutes.`;
    actions = (
      <Button disabled={busy} onClick={() => void run(refresh)}>
        Check again
      </Button>
    );
  } else if (posted) {
    status = account ? `Posted from ${account}` : "Posted";
    actions = (
      <>
        {action.external_url ? (
          <NavigationButton href={action.external_url} target="_blank" rel="noreferrer">
            View post
          </NavigationButton>
        ) : null}
        {blocker?.button ?? compose("Post again")}
      </>
    );
  } else if (unknownResult) {
    actions = blocker?.button ?? compose("Post again");
    result = (
      <Alert role="status" variant="warning">
        We couldn't confirm that your post went through. Check your {label} account before you post again.
      </Alert>
    );
  } else if (failed) {
    actions = blocker?.button ?? compose("Try again");
    result = (
      <Alert role="status" variant="danger">
        Nothing was posted. {FAILURE_MESSAGES[action.error_code ?? ""] ?? "Something went wrong."}
      </Alert>
    );
  }

  return (
    <>
      <ChannelRow channel={channel} status={status} actions={actions}>
        {result}
      </ChannelRow>
      {composing ? (
        <PostModal
          channel={channel}
          action={action}
          copy={copy}
          onCopyChange={setDraft}
          busy={busy}
          onClose={() => setComposing(false)}
          onCloseAutoFocus={(event) => {
            event.preventDefault();
            composeButton.current?.focus();
          }}
          onPost={() => void post()}
        />
      ) : null}
    </>
  );
};

const PostModal = ({
  channel,
  action,
  copy,
  onCopyChange,
  busy,
  onClose,
  onCloseAutoFocus,
  onPost,
}: {
  channel: MarketingChannel;
  action: MarketingAction;
  copy: string;
  onCopyChange: (copy: string) => void;
  busy: boolean;
  onClose: () => void;
  onCloseAutoFocus: (event: Event) => void;
  onPost: () => void;
}) => {
  const uid = React.useId();

  return (
    <Modal
      open
      className="w-175 max-w-[calc(100vw-2rem)] max-sm:p-4"
      onClose={onClose}
      onCloseAutoFocus={onCloseAutoFocus}
      allowClose={!busy}
      title={`Post on ${channel.label}`}
      footer={
        <>
          <Button disabled={busy} onClick={onClose}>
            Cancel
          </Button>
          <Button color="primary" disabled={busy || copy.trim() === ""} onClick={onPost}>
            {busy ? "Posting..." : "Post now"}
          </Button>
        </>
      }
    >
      <div className={action.image_url ? "grid gap-4 sm:grid-cols-2" : "grid gap-4"}>
        {action.image_url ? (
          <img
            src={action.image_url}
            alt="Cover image this post will use"
            className="max-h-48 w-full rounded border border-border object-contain sm:max-h-80"
          />
        ) : null}
        <Fieldset>
          <FieldsetTitle>
            <Label htmlFor={uid}>{action.image_url ? "Caption" : "Post"}</Label>
          </FieldsetTitle>
          <Textarea
            id={uid}
            value={copy}
            onChange={(e) => onCopyChange(e.target.value)}
            maxLength={MAX_COPY_LENGTH}
            rows={5}
            disabled={busy}
            aria-describedby={`${uid}-link`}
          />
          <FieldsetDescription id={`${uid}-link`} className="wrap-anywhere">
            Your link goes at the end:
            <br />
            {action.link_url}
          </FieldsetDescription>
          {channel.channel === "instagram" ? (
            <FieldsetDescription>
              People can't tap links in Instagram captions, so add it to your bio too.
            </FieldsetDescription>
          ) : null}
        </Fieldset>
      </div>
      <p>
        This goes public on <strong>@{channel.handle}</strong> right away. You can only delete it on {channel.label}.
      </p>
    </Modal>
  );
};
