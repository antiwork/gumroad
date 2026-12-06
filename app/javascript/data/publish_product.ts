import { cast } from "$app/utils/cast";
import { request, ResponseError } from "$app/utils/request";

type TogglePublishStateResponse =
  | {
      success: true;
      first_published_at: string | null;
      // The Discover gates this publish changed. Optional so an editor loaded from an older
      // server keeps working; absent means "the snapshot I have is still all I know".
      is_listed_on_discover?: boolean;
      discover_reasons?: Record<string, boolean>;
    }
  | { success: false; error_message: string };

export async function setProductPublished(id: string, publish: boolean) {
  const response = await request({
    url: publish ? Routes.publish_link_path(id) : Routes.unpublish_link_path(id),
    method: "POST",
    accept: "json",
  });
  const responseData = cast<TogglePublishStateResponse>(await response.json());
  if (!responseData.success) throw new ResponseError(responseData.error_message);
  return responseData;
}
