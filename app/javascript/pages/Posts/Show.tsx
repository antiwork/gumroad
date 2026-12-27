import { ArrowUpRight } from "@boxicons/react";
import { Head, usePage } from "@inertiajs/react";
import { EditorContent } from "@tiptap/react";
import * as React from "react";

import { PaginatedComments } from "$app/data/comments";
import { incrementPostViews } from "$app/data/view_event";
import { CreatorProfile } from "$app/parsers/profile";
import { cast } from "$app/utils/cast";
import { formatPostDate } from "$app/utils/date";

import { Button } from "$app/components/Button";
import { LoadingSpinner } from "$app/components/LoadingSpinner";
import { CommentsMetadataProvider, PostCommentsSection } from "$app/components/Post/PostCommentsSection";
import { Layout } from "$app/components/Profile/Layout";
import { useRichTextEditor } from "$app/components/RichTextEditor";
import { useUserAgentInfo } from "$app/components/UserAgent";
import { useRunOnce } from "$app/components/useRunOnce";

type RecentPost = {
  name: string;
  slug: string;
  published_at: string | null;
  truncated_description: string;
  purchase_id: string | null;
};

type PageProps = {
  subject: string;
  external_id: string;
  purchase_id: string | null;
  published_at: string | null;
  message: string;
  call_to_action: { url: string; text: string } | null;
  download_url: string | null;
  has_posts_on_profile: boolean;
  recent_posts: RecentPost[];
  paginated_comments: PaginatedComments | null;
  comments_max_allowed_depth: number;
  creator_profile: CreatorProfile;
  custom_styles: string;
};

export default function PostsShow() {
  const {
    subject,
    external_id,
    purchase_id,
    published_at,
    message,
    call_to_action,
    download_url,
    has_posts_on_profile,
    recent_posts,
    paginated_comments,
    comments_max_allowed_depth,
    creator_profile,
    custom_styles,
  } = cast<PageProps>(usePage().props);

  const userAgentInfo = useUserAgentInfo();
  const [pageLoaded, setPageLoaded] = React.useState(false);
  React.useEffect(() => setPageLoaded(true), []);
  useRunOnce(() => void incrementPostViews({ postId: external_id }));

  const editor = useRichTextEditor({
    ariaLabel: "Email message",
    initialValue: pageLoaded ? message : null,
    editable: false,
  });

  const publishedAtFormatted = formatPostDate(published_at, userAgentInfo.locale);

  return (
    <>
      <Head>
        <style>{custom_styles}</style>
      </Head>
      <Layout creatorProfile={creator_profile}>
        <header className="border-b border-border px-4 py-8">
          <div className="mx-auto grid max-w-6xl gap-2">
            <h1 className="text-4xl">{subject}</h1>
            <time>{publishedAtFormatted}</time>
          </div>
        </header>
        <article className="border-b border-border px-4 pt-8 lg:pt-12">
          {/* The bottom padding belongs here, not on the article: there it would land below the
              call to action instead of between the body and it. */}
          <div className="mx-auto grid max-w-6xl gap-8 pb-4 text-lg lg:pb-8">
            {pageLoaded ? null : <LoadingSpinner className="size-8" />}
            {/* dir="auto" gives the post a base direction from its first strong character;
                per-block direction for mixed-language content is handled by the
                unicode-bidi: plaintext rule in _rich_text.scss (gumroad-private#1244). */}
            <EditorContent className="rich-text" dir="auto" editor={editor} />
          </div>

          {call_to_action || download_url ? (
            <div className="mx-auto mb-4 grid max-w-6xl">
              {call_to_action ? (
                <p>
                  <Button asChild color="accent">
                    <a
                      href={call_to_action.url}
                      target="_blank"
                      style={{ whiteSpace: "normal" }}
                      rel="noopener noreferrer"
                    >
                      {call_to_action.text}
                    </a>
                  </Button>
                </p>
              ) : null}
              {download_url ? (
                <p>
                  <Button asChild color="accent">
                    <a href={download_url}>View content</a>
                  </Button>
                </p>
              ) : null}
            </div>
          ) : null}
        </article>
        {paginated_comments ? (
          <CommentsMetadataProvider
            value={{
              seller_id: creator_profile.external_id,
              commentable_id: external_id,
              purchase_id,
              max_allowed_depth: comments_max_allowed_depth,
            }}
          >
            <PostCommentsSection paginated_comments={paginated_comments} />
          </CommentsMetadataProvider>
        ) : null}
        {recent_posts.length > 0 ? (
          <>
            {recent_posts.map((post) => (
              <a
                key={post.slug}
                href={Routes.custom_domain_view_post_path(post.slug, { purchase_id: post.purchase_id })}
                className="flex justify-between border-b border-border px-4 py-8 no-underline lg:py-12"
              >
                <div>
                  <h2>{post.name}</h2>
                  <time>{formatPostDate(post.published_at, userAgentInfo.locale)}</time>
                </div>
                <ArrowUpRight className="size-5 text-lg max-sm:shrink-0" />
              </a>
            ))}
            {has_posts_on_profile ? (
              <a
                href={Routes.root_path()}
                className="flex justify-between border-b border-border px-4 py-8 no-underline lg:py-12"
              >
                <h2>See all posts from {creator_profile.name}</h2>
                <ArrowUpRight className="size-5 text-lg max-sm:shrink-0" />
              </a>
            ) : null}
          </>
        ) : null}
      </Layout>
    </>
  );
}
PostsShow.loggedInUserLayout = true;
