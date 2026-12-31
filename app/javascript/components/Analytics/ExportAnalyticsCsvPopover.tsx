import * as React from "react";

import { buildAnalyticsCsvFiles, downloadCsvFile, type AnalyticsCsvInput } from "$app/components/Analytics/exportCsv";
import { Button } from "$app/components/Button";
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "$app/components/Popover";

export const ExportAnalyticsCsvPopover = ({ input }: { input: AnalyticsCsvInput | null }) => {
  const [open, setOpen] = React.useState(false);
  // Checked only while open: the empty test scans the whole range when a file has no rows.
  const files = open && input ? buildAnalyticsCsvFiles(input) : [];

  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverAnchor>
        <PopoverTrigger asChild>
          <Button color="filled" disabled={!input}>
            Export analytics
          </Button>
        </PopoverTrigger>
      </PopoverAnchor>
      <PopoverContent align="end">
        <div className="flex max-w-[300px] flex-col gap-4">
          <h3>Download analytics as CSV</h3>
          <div>
            {files.every((file) => file.isEmpty)
              ? "No analytics for these products in this date range."
              : `Download CSV files for the products and dates you've selected.${
                  input?.returningCustomers
                    ? ' The "Returning customers by referrer" file covers all your products.'
                    : ""
                }`}
          </div>
          <div className="flex flex-col gap-2">
            {files.map((file) => (
              <Button
                key={file.label}
                disabled={file.isEmpty}
                onClick={() => {
                  downloadCsvFile(file);
                  setOpen(false);
                }}
              >
                {file.label}
              </Button>
            ))}
          </div>
        </div>
      </PopoverContent>
    </Popover>
  );
};
