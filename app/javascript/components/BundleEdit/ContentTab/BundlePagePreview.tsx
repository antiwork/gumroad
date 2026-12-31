import * as React from "react";

import { type RichContent } from "$app/parsers/richContent";

import { BundlePageTextView } from "$app/components/BundleEdit/ContentTab/BundlePageText";
import { type RetainedFile } from "$app/components/BundleEdit/RetainedFilesEditor";
import { BundleProduct } from "$app/components/BundleEdit/types";
import { Button } from "$app/components/Button";
import { FileRowContent } from "$app/components/FileRowContent";
import { Card, CardContent } from "$app/components/ui/Card";
import { Row, RowActions, RowContent, Rows } from "$app/components/ui/Rows";

// Mirrors the page buyers get for a bundle with files of its own (DownloadPage/WithContent).
export const BundlePagePreview = ({
  name,
  text,
  files,
  products,
}: {
  name: string;
  text: RichContent | null;
  files: RetainedFile[];
  products: BundleProduct[];
}) => (
  <div className="p-8">
    <header className="mb-4">
      <h1>{name}</h1>
    </header>
    <section className="grid gap-4">
      {text ? <BundlePageTextView text={text} /> : null}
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
