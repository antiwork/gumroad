import * as React from "react";

import { buildAnalyticsCsvFiles, downloadCsvFile, type AnalyticsCsvInput } from "$app/components/Analytics/exportCsv";
import { Button } from "$app/components/Button";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";

type CsvOption = {
  key: "daily-by-product" | "daily-by-referrer" | "countries";
  title: string;
  description: (grain: string) => string;
};

const CSV_OPTIONS: CsvOption[] = [
  {
    key: "daily-by-product",
    title: "Download by product",
    description: (grain) => `Views, sales, revenue and conversion rate for each product, ${grain}.`,
  },
  {
    key: "daily-by-referrer",
    title: "Download by referrer",
    description: (grain) => `Views, sales, revenue and conversion rate for each product and referrer, ${grain}.`,
  },
  {
    key: "countries",
    title: "Download by location",
    description: () => "Views, sales and revenue for each product, by country and US state, for the whole date range.",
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
  const grain = input?.hourly ? "by hour" : "by day";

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
          <Button disabled={disabled || !input}>Export analytics</Button>
        </PopoverTrigger>
      </PopoverAnchor>
      <PopoverContent align="end">
        <div className="flex max-w-[300px] flex-col gap-4">
          <div>Each CSV includes only the products and dates you've selected.</div>
          <div className="flex flex-col gap-2">
            {CSV_OPTIONS.map((option) => (
              <div key={option.key} className="flex flex-col gap-1">
                <Button onClick={() => handleDownload(option.key)}>{option.title}</Button>
                <div className="text-sm text-muted">{option.description(grain)}</div>
              </div>
            ))}
          </div>
        </div>
      </PopoverContent>
    </Popover>
  );
};
