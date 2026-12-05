import { Cog } from "@boxicons/react";
import { Link, router, usePage } from "@inertiajs/react";
import * as React from "react";

import { cast } from "$app/utils/cast";
import { classNames } from "$app/utils/classNames";
import { asyncVoid } from "$app/utils/promise";
import { assertResponseError, request, ResponseError } from "$app/utils/request";

import { Button, NavigationButton } from "$app/components/Button";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { showAlert } from "$app/components/server-components/Alert";
import { Card, CardContent } from "$app/components/ui/Card";
import { Details, DetailsToggle } from "$app/components/ui/Details";
import { PageHeader } from "$app/components/ui/PageHeader";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { Select } from "$app/components/ui/Select";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { Tab, Tabs } from "$app/components/ui/Tabs";

import taxesPlaceholder from "$assets/images/placeholders/taxes.png";

type TaxDocument = {
  document: string;
  type: string;
  year: number;
  form_type: string;
  gross: string;
  fees: string;
  taxes: string;
  affiliate_credit?: string;
  net: string;
  filed_at: string | null;
  transaction_report_available: boolean;
};

const FAQ_ITEMS: {
  id: string;
  question: string;
  answer: React.ReactNode;
}[] = [
  {
    id: "why-1099-k",
    question: "Why did I receive a 1099-K?",
    answer: (
      <>
        You received a 1099-K if your U.S.-based Gumroad account had over $20,000 in gross sales and more than 200
        transactions in the previous calendar year. The 1099-K is a purely informational form that summarizes the sales
        activity of your account and is designed to assist you in reporting your taxes.{" "}
        <a href="/help/article/15-1099s" target="_blank" rel="noreferrer">
          Learn more
        </a>
        .
      </>
    ),
  },
  {
    id: "how-gross-sales-calculated",
    question: "How is the 'Gross Sales' amount on my 1099-K calculated?",
    answer: (
      <>
        The 1099-K shows your total unadjusted transaction volume, not your actual payouts. It includes Gumroad fees,
        sales tax and VAT collected at checkout, affiliate commissions, and other adjustments, so it won't match the
        amount you were paid. Transactions are also grouped into tax years by the date the funds became available
        (usually a couple of days after the charge), so late-December sales may fall into the next year's form. For a
        transaction-by-transaction breakdown of your form, request the "Transaction report" listed under your 1099-K
        above.{" "}
        <a href="/help/article/15-1099s#mismatch" target="_blank" rel="noreferrer">
          Learn more
        </a>
        .
      </>
    ),
  },
  {
    id: "find-gumroad-fees",
    question: "Where can I find my Gumroad fees to deduct on my tax return?",
    answer: (
      <>
        You can download a CSV file of your sales data within a selected date range from the{" "}
        <a href="/customers">Sales tab</a>. The CSV will include a <b>Fees</b> column which shows Gumroad's fees plus
        any Apple/Google in-app fees. If you use Stripe Connect or PayPal Connect, check the <b>Stripe Fee Amount</b>{" "}
        and <b>PayPal Fee Amount</b> columns for their respective processing fees.{" "}
        <a href="/help/article/74-the-analytics-dashboard#sales-csv" target="_blank" rel="noreferrer">
          Learn more
        </a>
        .
      </>
    ),
  },
  {
    id: "report-income-no-1099",
    question: "Do I need to report income if I didn't receive a 1099-K?",
    answer:
      "Yes. Even if you didn't meet the IRS thresholds for a 1099-K, you are still required to report all income from Gumroad on your tax return.",
  },
];

const TaxCenterIndex = () => {
  const { documents, available_years, selected_year } = cast<{
    documents: TaxDocument[];
    available_years: number[];
    selected_year: number | null;
  }>(usePage().props);
  const loggedInUser = useLoggedInUser();
  const [isLoading, setIsLoading] = React.useState(false);
  const [downloadingFormType, setDownloadingFormType] = React.useState<string | null>(null);
  const [requestingReportFormType, setRequestingReportFormType] = React.useState<string | null>(null);

  const handleRequestTransactionReport = asyncVoid(async (doc: TaxDocument) => {
    setRequestingReportFormType(doc.form_type);
    try {
      const response = await request({
        method: "POST",
        accept: "json",
        url: Routes.tax_form_transaction_report_path(doc.year),
      });
      if (!response.ok) throw new ResponseError();
      showAlert("You will receive an email shortly with your transaction report.", "success");
    } catch (e) {
      assertResponseError(e);
      showAlert("Sorry, something went wrong. Please try again.", "error");
    }
    setRequestingReportFormType(null);
  });

  const handleYearChange = (year: number) => {
    router.reload({
      data: { year },
      onStart: () => setIsLoading(true),
      onFinish: () => setIsLoading(false),
      onError: () => showAlert("Something went wrong. Please try again.", "error"),
    });
  };

  const handleDownload = (_e: React.MouseEvent<HTMLAnchorElement>, formType: string) => {
    setDownloadingFormType(formType);

    const handleVisibilityChange = () => {
      if (!document.hidden) {
        setDownloadingFormType(null);
        document.removeEventListener("visibilitychange", handleVisibilityChange);
      }
    };

    document.addEventListener("visibilitychange", handleVisibilityChange);
  };

  const settingsAction = loggedInUser?.policies.settings_payments_user.show ? (
    <NavigationButton href={Routes.settings_payments_path()}>
      <Cog pack="filled" className="size-5" />
      Settings
    </NavigationButton>
  ) : null;

  return (
    <>
      <PageHeader
        inNav
        title="Payouts"
        actions={settingsAction ? <div className="flex gap-2">{settingsAction}</div> : undefined}
      >
        <Tabs>
          <Tab isSelected={false} asChild>
            <Link href={Routes.balance_path()}>Payouts</Link>
          </Tab>
          <Tab isSelected asChild>
            <Link href={Routes.tax_center_path()}>Taxes</Link>
          </Tab>
        </Tabs>
      </PageHeader>
      <section className="p-4 md:p-8">
        <div className="mb-4 flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
          <h2>Tax documents</h2>
          {selected_year ? (
            <div className="flex items-center gap-3">
              <Select
                aria-label="Tax year"
                disabled={isLoading}
                value={selected_year}
                onChange={(e) => handleYearChange(parseInt(e.target.value, 10))}
              >
                {available_years.map((year) => (
                  <option key={year} value={year}>
                    {year}
                  </option>
                ))}
              </Select>
            </div>
          ) : null}
        </div>

        {documents.length > 0 ? (
          <div className="paragraphs">
            <Table
              aria-label="Tax documents"
              aria-live="polite"
              className={classNames(isLoading && "pointer-events-none opacity-50")}
            >
              <TableHeader>
                <TableRow>
                  <TableHead>Document</TableHead>
                  <TableHead>Type</TableHead>
                  <TableHead>Gross</TableHead>
                  <TableHead>Fees</TableHead>
                  <TableHead>Taxes</TableHead>
                  <TableHead>Affiliate commission</TableHead>
                  <TableHead>Net</TableHead>
                  <TableHead>Filing status</TableHead>
                  <TableHead />
                </TableRow>
              </TableHeader>
              <TableBody>
                {documents.map((doc) => (
                  <React.Fragment key={doc.form_type}>
                    <TableRow>
                      <TableCell data-label="Document" className="whitespace-nowrap">
                        {doc.document}
                      </TableCell>
                      <TableCell data-label="Type" className="whitespace-nowrap">
                        {doc.type}
                      </TableCell>
                      <TableCell data-label="Gross" className="whitespace-nowrap">
                        {doc.gross}
                      </TableCell>
                      <TableCell data-label="Fees" className="whitespace-nowrap">
                        -{doc.fees}
                      </TableCell>
                      <TableCell data-label="Taxes" className="whitespace-nowrap">
                        -{doc.taxes}
                      </TableCell>
                      <TableCell data-label="Affiliate commission" className="whitespace-nowrap">
                        -{doc.affiliate_credit}
                      </TableCell>
                      <TableCell data-label="Net" className="whitespace-nowrap">
                        {doc.net}
                      </TableCell>
                      <TableCell data-label="Filing status">
                        {doc.filed_at ? `Filed with IRS on ${doc.filed_at}` : "Informational only (not filed with IRS)"}
                      </TableCell>
                      <TableCell data-label="" className="text-right">
                        <div className="flex justify-end">
                          <NavigationButton
                            size="sm"
                            className="w-full sm:w-auto"
                            href={Routes.download_tax_form_path(doc.year, doc.form_type)}
                            disabled={downloadingFormType === doc.form_type}
                            onClick={(e) => handleDownload(e, doc.form_type)}
                          >
                            {downloadingFormType === doc.form_type ? "Downloading..." : "Download"}
                          </NavigationButton>
                        </div>
                      </TableCell>
                    </TableRow>
                    {doc.transaction_report_available ? (
                      <TableRow>
                        <TableCell data-label="Document" className="whitespace-nowrap">
                          Transaction report
                        </TableCell>
                        <TableCell data-label="Type" className="whitespace-nowrap">
                          CSV report
                        </TableCell>
                        <TableCell colSpan={6} label="Description" hideLabel className="text-muted">
                          Breakdown of the Stripe transactions behind your {doc.document}, matched to your Gumroad sales
                          and sent to your email.
                        </TableCell>
                        <TableCell label="Actions" hideLabel className="text-right">
                          <div className="flex justify-end">
                            <Button
                              size="sm"
                              className="w-full sm:w-auto"
                              disabled={requestingReportFormType === doc.form_type}
                              onClick={() => handleRequestTransactionReport(doc)}
                            >
                              {requestingReportFormType === doc.form_type ? "Requesting..." : "Request report"}
                            </Button>
                          </div>
                        </TableCell>
                      </TableRow>
                    ) : null}
                  </React.Fragment>
                ))}
              </TableBody>
            </Table>
          </div>
        ) : (
          <Placeholder>
            <PlaceholderImage src={taxesPlaceholder} />
            <h2>Let's get your tax info ready.</h2>
            <p>Your 1099-K will appear here once it's available.</p>
          </Placeholder>
        )}
      </section>

      <section className="p-4 md:p-8">
        <h2 className="mb-4">Find answers to your tax questions</h2>
        <Card>
          {FAQ_ITEMS.map((item) => (
            <CardContent asChild details key={item.id}>
              <Details>
                <DetailsToggle chevronPosition="right" className="grow">
                  {item.question}
                </DetailsToggle>
                <p className="text-sm">{item.answer}</p>
              </Details>
            </CardContent>
          ))}
        </Card>
        <p className="mt-4 text-sm text-muted">
          Need more help? Search our <a href="/help">Help Center</a>.
        </p>
      </section>
    </>
  );
};

export default TaxCenterIndex;
