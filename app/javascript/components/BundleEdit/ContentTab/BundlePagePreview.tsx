import * as React from "react";

import { type RichContent } from "$app/parsers/richContent";

import { BundlePageTextView } from "$app/components/BundleEdit/ContentTab/BundlePageText";
import { type RetainedFile } from "$app/components/BundleEdit/RetainedFilesEditor";
import { BundleProduct } from "$app/components/BundleEdit/types";
import { Button } from "$app/components/Button";
import { FileRowContent } from "$app/components/FileRowContent";
import { Card, CardContent } from "$app/components/ui/Card";
import { Row, RowActions, RowContent, Rows } from "$app/components/ui/Rows";

// The text and files of the bundle's page, in the order buyers see them.
export type PagePart = { text: RichContent } | { file_ids: string[] };

const FileRows = ({ files }: { files: RetainedFile[] }) => (
  <Rows role="list" aria-label="Files">
    {files.map((file) => {
      const extension = file.filetype?.toUpperCase() ?? null;
      return (
        <Row key={file.id} role="listitem">
          <RowContent>
            <FileRowContent
              name={file.name}
              extension={extension}
              externalLinkUrl={null}
              details={
                <>
                  {extension ? <li>{extension}</li> : null}
                  {file.size ? <li>{file.size}</li> : null}
                </>
              }
            />
          </RowContent>
          <RowActions>
            <Button>Download</Button>
          </RowActions>
        </Row>
      );
    })}
  </Rows>
);

// Mirrors the page buyers get for a bundle with files of its own (DownloadPage/WithContent).
export const BundlePagePreview = ({
  name,
  pages,
  files,
  products,
}: {
  name: string;
  pages: PagePart[][];
  files: RetainedFile[];
  products: BundleProduct[];
}) => {
  const placedIds = new Set(pages.flat().flatMap((part) => ("file_ids" in part ? part.file_ids : [])));
  // The server puts a file that is added here at the end of the first page.
  const unplacedIds = files.filter(({ id }) => !placedIds.has(id)).map(({ id }) => id);
  const [firstPage = [], ...otherPages] = pages;
  const parts = [...firstPage, { file_ids: unplacedIds }, ...otherPages.flat()];

  return (
    <div className="p-8">
      <header className="mb-4">
        <h1>{name}</h1>
      </header>
      <section className="grid gap-4">
        {parts.map((part, index) => {
          if ("text" in part) return <BundlePageTextView key={index} text={part.text} />;
          const partFiles = part.file_ids.flatMap((id) => files.find((file) => file.id === id) ?? []);
          return partFiles.length > 0 ? <FileRows key={index} files={partFiles} /> : null;
        })}
        {products.length > 0 ? <h3 className="mt-4">Products in this bundle</h3> : null}
        {products.map((product) => (
          <Card key={product.id}>
            <CardContent>
              <div className="flex items-center gap-4">
                {product.thumbnail_url ? (
                  <img src={product.thumbnail_url} alt="" className="size-16 rounded object-cover" />
                ) : null}
                <h3>{product.name}</h3>
              </div>
              <Button color="accent">View content</Button>
            </CardContent>
          </Card>
        ))}
      </section>
    </div>
  );
};
