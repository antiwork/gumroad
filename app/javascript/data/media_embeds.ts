import { readJson, request } from "$app/utils/request";

export type MediaEmbedData = {
  html: string;
  title: string;
  url: string;
  provider_name?: string;
  thumbnail_url?: string;
};

/** Resolves to null when the link is not one we can embed. */
export const resolveMediaEmbed = async (url: string) =>
  (
    await readJson<{ embed: MediaEmbedData | null }>(
      await request({ method: "GET", accept: "json", url: Routes.internal_media_embed_path({ url }) }),
    )
  ).embed;
