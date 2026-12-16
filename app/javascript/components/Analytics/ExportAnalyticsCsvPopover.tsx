import * as React from "react";

import { buildAnalyticsCsvFiles, downloadCsvFile, type AnalyticsCsvInput } from "$app/components/Analytics/exportCsv";
import { Button } from "$app/components/Button";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";

type CsvOption = {
  key: "daily-by-product" | "daily-by-referrer" | "countries";
  title: string;
  description: string;
};

const CSV_OPTIONS: CsvOption[] = [
  {
    key: "daily-by-product",
    title: "Download by product",
    description: "Views, sales, revenue and conversion rate for each product, by day.",
  },
  {
    key: "daily-by-referrer",
    title: "Download by referrer",
    description: "Views, sales, revenue and conversion rate for each product and referrer, by day.",
  },
  {
    key: "countries",
    title: "Download by location",
    description: "Views, sales and revenue for each product, by country and US state, for the whole date range.",
  },
];

export const ExportAnalyticsCsvPopover = ({
  input,
  disabled = false,
}: {
  input: AnalyticsCsvInput | null;
  disabled?: boolean;
}) => {
  const [open, setOpen] = React.useState(false);

  const handleDownload = (key: string) => {
    if (!input) return;
    const file = buildAnalyticsCsvFiles(input).find((candidate) => candidate.key === key);
    if (file) downloadCsvFile(file);
    setOpen(false);
  };

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverAnchor>
        <PopoverTrigger asChild>
          <Button disabled={disabled || !input}>Download CSV</Button>
        </PopoverTrigger>
      </PopoverAnchor>
      <PopoverContent>
        <div className="flex flex-col gap-4">
          <h3>Download CSV</h3>
          <div>
            Each file includes only the products and dates you've selected. If you pick 7 days or fewer, the product and
            referrer files show each hour.
          </div>
          <div className="flex flex-col gap-2">
            {CSV_OPTIONS.map((option) => (
              <div key={option.key} className="flex flex-col gap-1">
                <Button onClick={() => handleDownload(option.key)}>{option.title}</Button>
                <div className="text-sm text-muted">{option.description}</div>
              </div>
            ))}
          </div>
        </div>
      </PopoverContent>
    </Popover>
  );
};
