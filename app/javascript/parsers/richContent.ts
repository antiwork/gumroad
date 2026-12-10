export type RichContent = {
  type?: string;
  attrs?: Record<string, unknown>;
  content?: RichContent[];
  marks?: Record<string, unknown>[];
  text?: string;
};

export type RichContentLayout = "list" | "grid";

export type RichContentPage = {
  page_id: string;
  title: string | null;
  variant_id: string | null;
  description: RichContent | null;
  // Sent only for a grid page; a missing key is the list.
  layout?: RichContentLayout;
  updated_at: string;
};
