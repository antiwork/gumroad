import { InfoCircle } from "@boxicons/react";
import { router, usePage } from "@inertiajs/react";
import React from "react";

import {
  ClickedUrl,
  getClickedUrls,
  MINIMUM_BEHAVIOR_SEGMENT_SIZE,
  Pagination,
  PublishedInstallment,
  WITHHELD_COUNT_TEXT,
} from "$app/data/installments";
import { assertDefined } from "$app/utils/assert";
import { cast } from "$app/utils/cast";
import { formatStatNumber } from "$app/utils/formatStatNumber";
import { asyncVoid } from "$app/utils/promise";
import { AbortError, assertResponseError } from "$app/utils/request";

import { useCurrentSeller } from "$app/components/CurrentSeller";
import { EmptyStatePlaceholder } from "$app/components/EmailsPage/EmptyStatePlaceholder";
import { EmailsLayout } from "$app/components/EmailsPage/Layout";
import {
  DeleteEmailModal,
  EmailSheetActions,
  LoadMoreButton,
  type RemainingSend,
} from "$app/components/EmailsPage/shared";
import { useEmailSearch } from "$app/components/EmailsPage/useEmailSearch";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { Modal } from "$app/components/Modal";
import { showAlert } from "$app/components/server-components/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Sheet, SheetHeader } from "$app/components/ui/Sheet";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useUserAgentInfo } from "$app/components/UserAgent";
import { WithTooltip } from "$app/components/WithTooltip";

import publishedPlaceholder from "$assets/images/placeholders/published_posts.png";

type PageProps = {
  installments: PublishedInstallment[];
  pagination: Pagination;
  has_posts: boolean;
};

export default function EmailsPublished() {
  const { installments, pagination, has_posts } = cast<PageProps>(usePage().props);

  const currentSeller = assertDefined(useCurrentSeller(), "currentSeller is required");
  const [selectedInstallmentId, setSelectedInstallmentId] = React.useState<string | null>(null);
  const [deletingInstallment, setDeletingInstallment] = React.useState<{ id: string; name: string } | null>(null);
  const [clickedUrlsInstallmentId, setClickedUrlsInstallmentId] = React.useState<string | null>(null);
  const [isLoadingMore, setIsLoadingMore] = React.useState(false);
  const selectedInstallment = selectedInstallmentId
    ? (installments.find((i) => i.external_id === selectedInstallmentId) ?? null)
    : null;
  const clickedUrlsInstallment = clickedUrlsInstallmentId
    ? (installments.find((i) => i.external_id === clickedUrlsInstallmentId) ?? null)
    : null;

  const { query, setQuery } = useEmailSearch();

  const handleLoadMore = () => {
    if (!pagination.next) return;
    router.reload({
      data: { page: pagination.next, query: query || undefined },
      only: ["installments", "pagination"],
      onStart: () => setIsLoadingMore(true),
      onFinish: () => setIsLoadingMore(false),
    });
  };

  const userAgentInfo = useUserAgentInfo();

  const deliveryLabel = (installment: PublishedInstallment) => {
    if (!installment.send_emails) return "n/a";
    if (!installment.delivery) return "Sent";
    return {
      sent: "Sent",
      sending: "Sending",
      waiting: "Waiting to send",
      incomplete: "Incomplete",
      expired: "Not sent",
      abandoned: "Not sent",
      stopped: "Stopped",
      too_few_recipients: "Not sent",
      sale_ended: "Sale ended",
      on_hold: "On hold",
      paused: "Paused",
      awaiting_release: "Awaiting release",
    }[installment.delivery.status];
  };
  // On mobile every row is a card, so a finished send keeps the lines it has today and only an
  // unfinished one earns a Status line. Desktop shows the column for every row.
  const isUnfinished = (installment: PublishedInstallment) =>
    installment.send_emails && installment.delivery !== null && installment.delivery.status !== "sent";

  const remainingSendFor = (delivery: PublishedInstallment["delivery"]): RemainingSend | null => {
    switch (delivery?.status) {
      case "incomplete":
        return delivery.retrying ? null : { kind: "rest", count: delivery.remaining_count };
      case "expired":
      case "abandoned":
        return { kind: "neverSent" };
      default:
        return null;
    }
  };

  const sentCountText = (installment: PublishedInstallment) =>
    installment.delivery_counts_withheld ? WITHHELD_COUNT_TEXT : formatStatNumber({ value: installment.sent_count });

  const resendEmailedText = (count: number | null) =>
    count === null ? WITHHELD_COUNT_TEXT : `${formatStatNumber({ value: count })} emailed`;

  // With delivery counts withheld a rate would give them back, so the open count is shown instead.
  const resendOpenedValue = (
    installment: PublishedInstallment,
    resend: PublishedInstallment["non_opener_resends"][number],
  ) => (installment.delivery_counts_withheld ? resend.open_count : resend.open_rate);
  const resendOpenedText = (
    installment: PublishedInstallment,
    resend: PublishedInstallment["non_opener_resends"][number],
  ) =>
    formatStatNumber({
      value: resendOpenedValue(installment, resend),
      suffix: installment.delivery_counts_withheld ? "" : "%",
      placeholder: "n/a",
    });

  const deliveryNote = (delivery: PublishedInstallment["delivery"], sentCount: number | null) => {
    if (!delivery || delivery.status === "sent") return null;
    const people = (count: number) => `${formatStatNumber({ value: count })} ${count === 1 ? "person" : "people"}`;
    switch (delivery.status) {
      case "sending":
        return delivery.remaining_count !== null
          ? `Still sending. ${people(delivery.remaining_count)} left.`
          : "Still sending.";
      case "waiting":
        return delivery.scheduled_for
          ? `Sends ${new Date(delivery.scheduled_for).toLocaleString(userAgentInfo.locale, {
              timeZone: currentSeller.timeZone.name,
              dateStyle: "medium",
              timeStyle: "short",
            })}, when your daily limit for large emails resets.`
          : "Sends when your daily limit for large emails resets.";
      case "expired":
        return "This email never got a turn under your daily limit for large emails, so we stopped trying before it went out late.";
      case "abandoned":
        return "A problem on our side stopped this email before it reached anyone.";
      case "too_few_recipients":
        return `Fewer than ${MINIMUM_BEHAVIOR_SEGMENT_SIZE} customers matched this email's filters when it was time to send, so it didn't go out.`;
      case "stopped":
        return `This newsletter was retired, so we stopped sending this email.${delivery.delivered_count === null ? "" : ` ${people(delivery.delivered_count)} got it.`}`;
      case "sale_ended":
        return "The sale ended. We won’t send any more of this email.";
      case "on_hold":
        return "The rest of this email is on hold until our team reviews delivery to the first group.";
      case "paused":
        return "We stopped this email after checking the first group. We won’t send the rest.";
      case "awaiting_release":
        return "We’re checking delivery to the first group before sending the rest.";
      case "incomplete": {
        // Emailed shows the post's total, which can differ from this send's own count after a
        // resend; repeat the count only when it adds something.
        const got =
          delivery.delivered_count === null || delivery.delivered_count === sentCount
            ? ""
            : `${people(delivery.delivered_count)} got this email. `;
        const missing =
          delivery.remaining_count !== null ? `${people(delivery.remaining_count)} have` : "Some people have";
        return `${got}${missing} not received it yet.${delivery.retrying ? " We are retrying automatically." : ""}`;
      }
    }
  };

  return (
    <EmailsLayout selectedTab="published" hasPosts={has_posts} query={query} onQueryChange={setQuery}>
      <div className="space-y-4 p-4 md:p-8">
        {installments.length > 0 ? (
          <>
            <Table aria-live="polite" aria-label="Published">
              <TableHeader>
                <TableRow>
                  <TableHead>Subject</TableHead>
                  <TableHead>Date</TableHead>
                  <TableHead>Emailed</TableHead>
                  <TableHead>Status</TableHead>
                  <TableHead>Opened</TableHead>
                  <TableHead>Clicks</TableHead>
                  <TableHead>
                    Views{" "}
                    <WithTooltip
                      position="top"
                      tip="Views only apply to emails published on your profile."
                      className="whitespace-normal"
                    >
                      <InfoCircle className="size-5" />
                    </WithTooltip>
                  </TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {installments.map((installment) => (
                  <React.Fragment key={installment.external_id}>
                    <TableRow
                      selected={installment.external_id === selectedInstallmentId}
                      onClick={() => setSelectedInstallmentId(installment.external_id)}
                    >
                      <TableCell>{installment.name}</TableCell>
                      <TableCell className="whitespace-nowrap">
                        {new Date(installment.published_at).toLocaleDateString(userAgentInfo.locale, {
                          day: "numeric",
                          month: "short",
                          year: "numeric",
                          timeZone: currentSeller.timeZone.name,
                        })}
                      </TableCell>
                      <TableCell className="whitespace-nowrap">
                        {installment.send_emails ? sentCountText(installment) : "n/a"}
                      </TableCell>
                      <TableCell
                        className={isUnfinished(installment) ? "whitespace-nowrap" : "whitespace-nowrap max-lg:hidden"}
                      >
                        {deliveryLabel(installment)}
                      </TableCell>
                      <TableCell className="whitespace-nowrap">
                        {installment.send_emails
                          ? formatStatNumber(
                              installment.delivery_counts_withheld
                                ? { value: installment.open_count }
                                : { value: installment.open_rate, suffix: "%" },
                            )
                          : "n/a"}
                      </TableCell>
                      <TableCell className="whitespace-nowrap">
                        {/* click_count goes up in the same write as a per-URL count, so a non-zero count means there are URLs to list. */}
                        {installment.click_count > 0 ? (
                          <LinkButton
                            className="decoration-dotted underline-offset-2 hover:decoration-solid"
                            aria-label={`View clicked URLs for ${installment.name}`}
                            onClick={(e) => {
                              // Clicking the count should only open the clicked-URLs
                              // modal, not also select the row (which opens the
                              // installment detail sheet underneath the modal).
                              e.stopPropagation();
                              setClickedUrlsInstallmentId(installment.external_id);
                            }}
                          >
                            {formatStatNumber({ value: installment.click_count })}
                          </LinkButton>
                        ) : (
                          formatStatNumber({ value: installment.click_count })
                        )}
                      </TableCell>
                      <TableCell className="whitespace-nowrap">
                        {formatStatNumber({
                          value: installment.view_count,
                          placeholder: "n/a",
                        })}
                      </TableCell>
                      {/* On mobile every table row renders as its own bordered card, which made each
                          resend sub-row look like a separate email. Below lg we fold the resends into
                          the parent email's card instead; the dedicated sub-rows below stay desktop-only. */}
                      {installment.non_opener_resends.some((resend) => resend.completed) ? (
                        <TableCell className="lg:hidden">
                          <div className="grid gap-1 text-sm text-muted">
                            {installment.non_opener_resends
                              .filter((resend) => resend.completed)
                              .map((resend) => (
                                <div key={`${installment.external_id}-resend-mobile-${resend.requested_at}`}>
                                  ↳ Resend to non-openers —{" "}
                                  {new Date(resend.requested_at).toLocaleDateString(userAgentInfo.locale, {
                                    day: "numeric",
                                    month: "short",
                                    year: "numeric",
                                    timeZone: currentSeller.timeZone.name,
                                  })}
                                  {" · "}
                                  {resendEmailedText(resend.delivery_count)}
                                  {" · "}
                                  {resendOpenedText(installment, resend)} opened
                                </div>
                              ))}
                          </div>
                        </TableCell>
                      ) : null}
                    </TableRow>
                    {installment.non_opener_resends
                      .filter((resend) => resend.completed)
                      .map((resend) => (
                        <TableRow
                          key={`${installment.external_id}-resend-${resend.requested_at}`}
                          className="max-lg:hidden"
                          selected={installment.external_id === selectedInstallmentId}
                          onClick={() => setSelectedInstallmentId(installment.external_id)}
                        >
                          <TableCell className="pl-8 text-muted">↳ Resend to non-openers</TableCell>
                          <TableCell className="whitespace-nowrap text-muted">
                            {new Date(resend.requested_at).toLocaleDateString(userAgentInfo.locale, {
                              day: "numeric",
                              month: "short",
                              year: "numeric",
                              timeZone: currentSeller.timeZone.name,
                            })}
                          </TableCell>
                          <TableCell className="whitespace-nowrap text-muted">
                            {formatStatNumber({ value: resend.delivery_count, placeholder: WITHHELD_COUNT_TEXT })}
                          </TableCell>
                          <TableCell className="whitespace-nowrap text-muted">n/a</TableCell>
                          <TableCell className="whitespace-nowrap text-muted">
                            {resendOpenedText(installment, resend)}
                          </TableCell>
                          <TableCell className="whitespace-nowrap text-muted">n/a</TableCell>
                          <TableCell className="whitespace-nowrap text-muted">n/a</TableCell>
                        </TableRow>
                      ))}
                  </React.Fragment>
                ))}
              </TableBody>
            </Table>
            {pagination.next ? <LoadMoreButton isLoading={isLoadingMore} onClick={handleLoadMore} /> : null}
            {selectedInstallment ? (
              <Sheet open onOpenChange={() => setSelectedInstallmentId(null)}>
                <SheetHeader>{selectedInstallment.name}</SheetHeader>
                <Card>
                  <CardContent>
                    <h5>{isUnfinished(selectedInstallment) ? "Published" : "Sent"}</h5>
                    {new Date(selectedInstallment.published_at).toLocaleString(userAgentInfo.locale, {
                      timeZone: currentSeller.timeZone.name,
                    })}
                  </CardContent>
                  <CardContent>
                    <h5 className="grow font-bold">Emailed</h5>
                    {selectedInstallment.send_emails ? sentCountText(selectedInstallment) : "n/a"}
                  </CardContent>
                  <CardContent>
                    <h5 className="grow font-bold">Status</h5>
                    {deliveryLabel(selectedInstallment)}
                  </CardContent>
                  {selectedInstallment.send_emails &&
                  deliveryNote(selectedInstallment.delivery, selectedInstallment.sent_count) ? (
                    <CardContent>
                      <p className="text-sm text-muted">
                        {deliveryNote(selectedInstallment.delivery, selectedInstallment.sent_count)}
                      </p>
                    </CardContent>
                  ) : null}
                  <CardContent>
                    <h5 className="grow font-bold">Opened</h5>
                    {selectedInstallment.send_emails
                      ? selectedInstallment.open_rate !== null
                        ? `${formatStatNumber({ value: selectedInstallment.open_count })} (${formatStatNumber({ value: selectedInstallment.open_rate, suffix: "%" })})`
                        : formatStatNumber({
                            value: selectedInstallment.delivery_counts_withheld ? selectedInstallment.open_count : null,
                          })
                      : "n/a"}
                  </CardContent>
                  <CardContent>
                    <h5 className="grow font-bold">Clicks</h5>
                    {selectedInstallment.send_emails
                      ? selectedInstallment.click_rate !== null
                        ? `${formatStatNumber({ value: selectedInstallment.click_count })} (${formatStatNumber({ value: selectedInstallment.click_rate, suffix: "%" })})`
                        : formatStatNumber({
                            value: selectedInstallment.delivery_counts_withheld
                              ? selectedInstallment.click_count
                              : null,
                          })
                      : "n/a"}
                  </CardContent>
                  <CardContent>
                    <h5 className="grow font-bold">Views</h5>
                    {formatStatNumber({
                      value: selectedInstallment.view_count,
                      placeholder: "n/a",
                    })}
                  </CardContent>
                  {selectedInstallment.non_opener_resends.length > 0 ? (
                    <CardContent>
                      <h5 className="font-bold">Resends to non-openers</h5>
                      <ul className="mt-1 grid gap-1">
                        {selectedInstallment.non_opener_resends.map((resend, i) => (
                          <li key={i} className="text-sm">
                            {new Date(resend.requested_at).toLocaleString(userAgentInfo.locale, {
                              timeZone: currentSeller.timeZone.name,
                            })}
                            {resend.completed
                              ? ` — ${resendEmailedText(resend.delivery_count)}${
                                  resendOpenedValue(selectedInstallment, resend) !== null
                                    ? `, ${resendOpenedText(selectedInstallment, resend)} opened`
                                    : ""
                                }`
                              : resend.expired
                                ? " — not sent"
                                : " — in progress"}
                          </li>
                        ))}
                      </ul>
                    </CardContent>
                  ) : null}
                </Card>
                <EmailSheetActions
                  installment={selectedInstallment}
                  allowResend={selectedInstallment.can_resend_to_non_openers}
                  remainingSend={remainingSendFor(selectedInstallment.delivery)}
                  onDelete={() =>
                    setDeletingInstallment({
                      id: selectedInstallment.external_id,
                      name: selectedInstallment.name,
                    })
                  }
                />
              </Sheet>
            ) : null}
            {clickedUrlsInstallment ? (
              <ClickedUrlsModal
                installment={clickedUrlsInstallment}
                onClose={() => setClickedUrlsInstallmentId(null)}
              />
            ) : null}
            <DeleteEmailModal
              installment={deletingInstallment}
              onClose={() => setDeletingInstallment(null)}
              warningMessage="Customers who had access will no longer be able to see it. This action cannot be undone."
            />
          </>
        ) : (
          <EmptyStatePlaceholder
            title="Connect with your customers."
            description="Post new updates, send email broadcasts, and use powerful automated workflows to connect and grow your audience."
            placeholderImage={publishedPlaceholder}
          />
        )}
      </div>
    </EmailsLayout>
  );
}

const ClickedUrlsModal = ({ installment, onClose }: { installment: PublishedInstallment; onClose: () => void }) => {
  const [clickedUrls, setClickedUrls] = React.useState<ClickedUrl[] | null>(null);

  React.useEffect(() => {
    const abort = new AbortController();
    asyncVoid(async () => {
      try {
        setClickedUrls(await getClickedUrls(installment.external_id, abort.signal));
      } catch (error) {
        if (error instanceof AbortError) return;
        assertResponseError(error);
        showAlert("Couldn't load clicked URLs. Please try again.", "error");
        onClose();
      }
    })();
    return () => abort.abort();
  }, [installment.external_id]);

  return (
    <Modal open title="Clicked URLs" onClose={onClose} className="w-full max-w-2xl">
      <p className="text-muted">{installment.name}</p>
      {clickedUrls ? (
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>URL</TableHead>
              <TableHead className="text-right">Clicks</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {clickedUrls.map(({ url, count }) => (
              <TableRow key={url}>
                <TableCell className="break-all whitespace-normal">{url}</TableCell>
                <TableCell className="text-right whitespace-nowrap">{formatStatNumber({ value: count })}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      ) : (
        <div className="flex justify-center">
          <LoadingSpinner className="size-8" />
        </div>
      )}
    </Modal>
  );
};
