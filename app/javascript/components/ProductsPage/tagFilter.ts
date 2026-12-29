export type TagFilter = { value: string | null; onChange: (tag: string | null) => void };

// The tag held in the browser changes on click, before the server answers, but it can come from a hand-typed URL.
// Written the way `Tag.normalize_name` does, it matches the names in the rows.
export const buildTagFilter = (
  enabled: boolean,
  tag: string | null,
  onChange: TagFilter["onChange"],
): TagFilter | undefined =>
  enabled ? { value: tag?.toLowerCase().trim().replace(/\s+/gu, " ") || null, onChange } : undefined;
