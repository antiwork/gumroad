import { DotsHorizontalRounded } from "@boxicons/react";
import { parseISO } from "date-fns";
import * as React from "react";

import {
  addComment as addCommentRequest,
  Comment,
  deleteComment as deleteCommentRequest,
  fetchPaginatedComments,
  PaginatedComments,
  updateComment,
} from "$app/data/comments";
import { classNames } from "$app/utils/classNames";
import { formatDate } from "$app/utils/date";
import { assertResponseError } from "$app/utils/request";

import { Button } from "$app/components/Button";
import { UserAvatar } from "$app/components/Communities/UserAvatar";
import { useAppDomain } from "$app/components/DomainSettings";
import { useLoggedInUser } from "$app/components/LoggedInUser";
import { Modal } from "$app/components/Modal";
import { Popover, PopoverClose, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { showAlert } from "$app/components/server-components/Alert";
import { LinkButton } from "$app/components/ui/LinkButton";
import { Pill } from "$app/components/ui/Pill";
import { Textarea } from "$app/components/ui/Textarea";

import defaultUserAvatar from "$assets/images/user-avatar.png";

type CommentsMetadata = {
  seller_id: string;
  commentable_id: string;
  purchase_id: null | string;
  max_allowed_depth: number;
};
const Context = React.createContext<CommentsMetadata | null>(null);
export const CommentsMetadataProvider = Context.Provider;
export const useCommentsMetadata = (): CommentsMetadata => {
  const value = React.useContext(Context);
  if (value === null) {
    throw new Error(
      "Cannot read from CommentsMetadata context, make sure CommentsMetadataProvider is used higher up in the tree",
    );
  }

  return value;
};
type CommentWithReplies = Comment & { replies: CommentWithReplies[] };

type Props = { paginated_comments: PaginatedComments };
export const PostCommentsSection = ({ paginated_comments }: Props) => {
  const { commentable_id, purchase_id } = useCommentsMetadata();
  const loggedInUser = useLoggedInUser();

  const [loadingMore, setLoadingMore] = React.useState(false);
  const [data, setData] = React.useState<PaginatedComments>(paginated_comments);
  const loadMoreComments = async () => {
    if (loadingMore) return;
    setLoadingMore(true);
    try {
      const loaded = await fetchPaginatedComments({
        commentable_id,
        purchase_id,
        page: data.pagination.next,
      });
      setData({ ...data, pagination: loaded.pagination, comments: [...data.comments, ...loaded.comments] });
    } catch (e) {
      assertResponseError(e);
      showAlert("An error occurred while loading more comments", "error");
    }
    setLoadingMore(false);
  };

  const [commentToDelete, setCommentToDelete] = React.useState<{ comment: Comment; deleting: boolean } | null>(null);
  const deleteComment = async () => {
    if (!commentToDelete || commentToDelete.deleting) return;
    setCommentToDelete({ ...commentToDelete, deleting: true });
    try {
      const deletedCommentIds = await deleteCommentRequest({
        commentable_id,
        purchase_id,
        id: commentToDelete.comment.id,
      });
      showAlert("Successfully deleted the comment", "success");
      setCommentToDelete(null);
      setData((data) => ({
        ...data,
        comments: data.comments.filter((comment) => comment.id !== commentToDelete.comment.id),
        count: data.count - deletedCommentIds.length,
      }));
    } catch (e) {
      setCommentToDelete({ ...commentToDelete, deleting: false });
      assertResponseError(e);
      showAlert("An error occurred while deleting the comment", "error");
    }
  };

  const [draft, setDraft] = React.useState<string | null>(null);
  const [posting, setPosting] = React.useState(false);
  const upsertComment = (comment: Comment) => {
    const existing = data.comments.find(({ id }) => id === comment.id);
    if (existing)
      setData((data) => ({
        ...data,
        comments: data.comments.map((c) => (c.id === comment.id ? comment : c)),
      }));
    else setData((data) => ({ ...data, comments: [...data.comments, comment], count: data.count + 1 }));
  };
  const addComment = async () => {
    if (!draft) return;
    setPosting(true);

    try {
      const comment = await addCommentRequest({
        commentable_id,
        purchase_id,
        content: draft,
        parent_id: null,
      });
      showAlert("Successfully posted your comment", "success");
      upsertComment(comment);
      setDraft(null);
    } catch (e) {
      assertResponseError(e);
      showAlert(`An error occurred while posting your comment - ${e.message}`, "error");
    }
    setPosting(false);
  };
  const confirmCommentDeletion = (comment: Comment) => {
    setCommentToDelete({ comment, deleting: false });
  };

  const nestedComments = React.useMemo(() => nestComments(data.comments), [data.comments]);

  return (
    <section className="border-b border-border p-4 lg:py-12">
      <div className="mx-auto grid max-w-6xl gap-8">
        <h2>
          {data.count} {data.count === 1 ? "comment" : "comments"}
        </h2>
        <CommentTextarea value={draft || ""} onChange={(event) => setDraft(event.target.value)} disabled={posting}>
          <Button
            color="primary"
            disabled={!(loggedInUser || purchase_id) || !draft || posting}
            onClick={() => void addComment()}
          >
            {posting ? "Posting..." : "Post"}
          </Button>
        </CommentTextarea>
        {nestedComments.length > 0 ? <hr /> : null}
        <div className="grid gap-6">
          {nestedComments.map((comment) => (
            <CommentContainer
              key={comment.id}
              comment={comment}
              upsertComment={upsertComment}
              confirmCommentDeletion={confirmCommentDeletion}
            />
          ))}
        </div>
        {data.pagination.next !== null ? (
          <div className="mt-6 flex justify-center">
            <Button disabled={loadingMore} onClick={() => void loadMoreComments()}>
              {loadingMore ? "Loading more comments..." : "Load more comments"}
            </Button>
          </div>
        ) : null}

        {commentToDelete ? (
          <Modal
            open
            allowClose={!commentToDelete.deleting}
            onClose={() => setCommentToDelete(null)}
            title="Delete comment"
            footer={
              <>
                <Button disabled={commentToDelete.deleting} onClick={() => setCommentToDelete(null)}>
                  Cancel
                </Button>
                {commentToDelete.deleting ? (
                  <Button color="danger" disabled>
                    Deleting...
                  </Button>
                ) : (
                  <Button color="danger" onClick={() => void deleteComment()}>
                    Confirm
                  </Button>
                )}
              </>
            }
          >
            <h4>Are you sure?</h4>
          </Modal>
        ) : null}
      </div>
    </section>
  );
};

// A level of a thread is indented by 24px below sm and by 36px above it, so that the deepest reply on a phone still has
// room for its text. The lines run from the middle of one avatar to the middle of the next.
const avatarClassName = "col-start-1 row-span-2 row-start-1 sm:h-12 sm:w-12";
const replyClassName = "relative mt-5 -ml-4 max-w-none sm:-ml-6";
const replyElbowClassName =
  "absolute -top-12 right-full -left-2 h-16 w-2 rounded-bl-lg border-b border-l border-border sm:-left-3 sm:h-18 sm:w-3";
const replyLineClassName = "absolute top-0 -left-2 h-full border-l border-border sm:-left-3";

type CommentContainerProps = {
  comment: CommentWithReplies;
  upsertComment: (comment: Comment) => void;
  confirmCommentDeletion: (comment: Comment) => void;
};
const CommentContainer = ({ comment, upsertComment, confirmCommentDeletion }: CommentContainerProps) => {
  const { seller_id, purchase_id, max_allowed_depth, commentable_id } = useCommentsMetadata();
  const loggedInUser = useLoggedInUser();
  const [isPosting, setIsPosting] = React.useState(false);
  const [editDraft, setEditDraft] = React.useState<string | null>(null);
  const update = async () => {
    if (!editDraft) return;
    setIsPosting(true);
    try {
      const updated = await updateComment({
        commentable_id,
        purchase_id,
        id: comment.id,
        content: editDraft,
      });
      showAlert("Successfully updated the comment", "success");
      upsertComment(updated);
      setEditDraft(null);
    } catch (e) {
      assertResponseError(e);
      showAlert(`An error occurred while updating the comment - ${e.message}`, "error");
    }
    setIsPosting(false);
  };
  const [replyDraft, setReplyDraft] = React.useState<string | null>(null);
  const postReply = async () => {
    if (!replyDraft) return;
    setIsPosting(true);
    try {
      const reply = await addCommentRequest({
        commentable_id,
        purchase_id,
        content: replyDraft,
        parent_id: comment.id,
      });
      showAlert("Successfully posted your comment", "success");
      setReplyDraft(null);
      upsertComment(reply);
    } catch (e) {
      assertResponseError(e);
      showAlert(`An error occurred while posting your comment - ${e.message}`, "error");
    }
    setIsPosting(false);
  };

  return (
    <article className="override grid grid-cols-[max-content_1fr] gap-x-2 gap-y-3 sm:gap-x-3">
      <UserAvatar size="medium" className={avatarClassName} alt="" src={comment.author_avatar_url} />
      <div className="relative col-start-2 grid gap-3 whitespace-pre-wrap">
        {comment.replies.length > 0 || replyDraft != null ? (
          <div className="absolute top-8 -left-6 h-[calc(100%-2rem)] border-l border-border sm:top-12 sm:-left-9 sm:h-[calc(100%-3rem)]" />
        ) : null}
        <header className="flex flex-wrap items-center gap-3">
          <span className="text-decoration-none font-bold">{comment.author_name}</span>
          <time title={formatDate(parseISO(comment.created_at))}>{comment.created_at_humanized}</time>
          {comment.author_id === seller_id ? <Pill size="small">Creator</Pill> : null}
          <div className="ml-auto">
            {comment.is_editable || comment.is_deletable ? (
              <Popover>
                <PopoverTrigger aria-label="Open comment action menu">
                  <DotsHorizontalRounded className="size-5" />
                </PopoverTrigger>
                <PopoverContent>
                  <div className="grid gap-3">
                    {comment.is_editable ? (
                      <PopoverClose asChild>
                        <Button onClick={() => setEditDraft(comment.content.original)}>Edit</Button>
                      </PopoverClose>
                    ) : null}
                    {comment.is_deletable ? (
                      <PopoverClose asChild>
                        <Button color="danger" onClick={() => confirmCommentDeletion(comment)}>
                          Delete
                        </Button>
                      </PopoverClose>
                    ) : null}
                  </div>
                </PopoverContent>
              </Popover>
            ) : null}
          </div>
        </header>
        {editDraft ? (
          <CommentTextarea
            value={editDraft}
            onChange={(event) => setEditDraft(event.target.value)}
            disabled={isPosting}
            showAvatar={false}
          >
            <Button onClick={() => setEditDraft(null)} disabled={isPosting}>
              Cancel
            </Button>

            <Button color="primary" disabled={isPosting} onClick={() => void update()}>
              {isPosting ? "Updating..." : "Update"}
            </Button>
          </CommentTextarea>
        ) : (
          <p dangerouslySetInnerHTML={{ __html: comment.content.formatted }} />
        )}
        {replyDraft == null && comment.depth < max_allowed_depth ? (
          <footer>
            <LinkButton onClick={() => setReplyDraft("")}>Reply</LinkButton>
          </footer>
        ) : null}
      </div>
      <div className="col-start-2">
        {replyDraft != null ? (
          <div className={replyClassName}>
            <div className={replyElbowClassName} />
            {comment.replies.length > 0 ? <div className={replyLineClassName} /> : null}
            <CommentTextarea
              value={replyDraft}
              onChange={(event) => setReplyDraft(event.target.value)}
              disabled={isPosting}
            >
              <Button onClick={() => setReplyDraft(null)} disabled={isPosting}>
                Cancel
              </Button>

              <Button
                color="primary"
                disabled={!(loggedInUser || purchase_id) || isPosting}
                onClick={() => void postReply()}
              >
                {isPosting ? "Posting..." : "Post"}
              </Button>
            </CommentTextarea>
          </div>
        ) : null}
      </div>
      <div className="col-start-2">
        {comment.replies.map((reply, index) => (
          <div key={reply.id} className={replyClassName}>
            <div className={replyElbowClassName} />
            {index < comment.replies.length - 1 ? <div className={replyLineClassName} /> : null}
            <CommentContainer
              comment={reply}
              key={reply.id}
              upsertComment={upsertComment}
              confirmCommentDeletion={confirmCommentDeletion}
            />
          </div>
        ))}
      </div>
    </article>
  );
};

const CommentTextarea = ({
  children,
  showAvatar = true,
  ...props
}: React.ComponentProps<"textarea"> & { showAvatar?: boolean }) => {
  const appDomain = useAppDomain();
  const { purchase_id } = useCommentsMetadata();
  const loggedInUser = useLoggedInUser();
  const ref = React.useRef<HTMLTextAreaElement | null>(null);
  React.useEffect(() => {
    if (!ref.current) return;

    ref.current.style.height = "inherit";
    ref.current.style.height = `${ref.current.scrollHeight}px`;
  }, [props.value]);

  return (
    <section
      className={classNames(
        "override grid gap-3",
        showAvatar && "relative grid-cols-[max-content_1fr] gap-x-2 sm:gap-x-3",
      )}
    >
      <h3 className="sr-only">Write a comment</h3>
      {showAvatar ? (
        <UserAvatar
          size="medium"
          className={avatarClassName}
          alt=""
          src={loggedInUser?.avatarUrl ?? defaultUserAvatar}
        />
      ) : null}
      {loggedInUser || purchase_id ? (
        <Textarea ref={ref} rows={1} placeholder="Write a comment" {...props} />
      ) : (
        <div>
          <a href={Routes.login_url({ host: appDomain })}>Log in</a> or{" "}
          <a href={Routes.signup_url({ host: appDomain })}>Register</a> to join the conversation
        </div>
      )}
      {loggedInUser != null || purchase_id != null ? (
        <div className="flex flex-wrap justify-end gap-3">{children}</div>
      ) : null}
    </section>
  );
};

const nestComments = (comments: readonly Comment[], id: string | null = null): CommentWithReplies[] =>
  comments
    .filter((comment) => comment.parent_id === id)
    .map((comment) => ({ ...comment, replies: nestComments(comments, comment.id) }));
