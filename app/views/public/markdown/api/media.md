# Gumroad API: Media library

### GET /media

Lists the files in the authenticated user's media library, newest first. Requires the `view_profile` scope.

The media library hosts images on Gumroad's own storage so they can be displayed on your public pages. Custom product and profile pages render under a Content Security Policy that blocks images loaded from other sites — only inline `data:`/`blob:` images and Gumroad's own public asset hosts are allowed — so an image hosted elsewhere will not load there. Upload it here first and embed the returned `url`. Files belong to your account rather than to a single product, so the same image can be used across as many pages as you like.

Pass `include_usage=true` to start a background usage scan. Poll this endpoint while `usage_status` is `pending`. If the scan is `unavailable`, try again later. When the scan is `ready`, each file has a `used` field. `used: false` means no reference was found when the scan finished. Check recent page edits before deleting a file.

```
https://api.gumroad.com/v2/media
```

#### Parameters:

- **include_usage** (optional) - true to start or poll a background usage scan

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **media** *(array)* — Array of media files
  - **id** *(string)* — The file's unique ID; pass to DELETE /media/:id
  - **name** *(string)* — The file's display name
  - **extension** *(string)* — The uppercased file extension, e.g. PNG. Derived from the filename, so a filename with no extension yields the filename itself
  - **file_size** *(number | null)* — Size in bytes; null if no file is attached
  - **url** *(string | null)* — Public CDN URL for the file — this is what you embed in a custom page
  - **status** *(object)* — Upload status; always { "type": "saved" } for a stored file
  - **file_group** *(string | null)* — Broad file category matched from the extension, e.g. 'image'; null when nothing matches. The match is a substring one, so a filename with no extension is matched against the whole name
  - **created_at** *(string)* — ISO 8601 timestamp of when the file was uploaded
  - **used** *(boolean)* — Only when usage_status is ready. Whether the file's URL appeared in any of your pages, product descriptions, product content, posts or profile sections, including deleted ones, when the scan ran
- **limit** *(number)* — How many files your media library may hold at a time
- **usage_status** *(string)* — With include_usage=true: pending, ready, or unavailable
- **usage_checked_at** *(string)* — When a ready usage scan finished, in ISO 8601 format

cURL example:

```
curl https://api.gumroad.com/v2/media \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Example response:

```
{
  "success": true,
  "media": [
    {
      "id": "k7m2q9x4tb1zn6dw",
      "name": "logo",
      "extension": "PNG",
      "file_size": 18422,
      "url": "https://public-files.gumroad.com/abc123/logo.png",
      "status": { "type": "saved" },
      "file_group": "image",
      "created_at": "2026-03-01T12:00:00Z"
    }
  ],
  "limit": 500
}
```

### POST /media

Uploads an image to the media library, either from a publicly reachable URL that Gumroad downloads for you or from a signed blob ID produced by a direct upload. Requires the `edit_profile` scope.

Images may be up to 10 MB, and the file type is determined by inspecting the bytes rather than trusting the file extension. SVG is not accepted, because these files are served from a Gumroad domain and SVG can carry script. An account can hold 500 files by default. To see your limit, check the `limit` field of `GET /v2/media`. To raise it, contact support.

Uploads are rate limited to 20 per 10 minutes. Accounts that are suspended or closed cannot upload, and a token holding only the broad `account` scope is rejected — this endpoint requires `edit_profile` specifically.

To use `signed_blob_id`, first reserve a direct upload with `POST /v2/direct_uploads` passing `purpose=media`, upload the bytes to the URL it returns with every header from `direct_upload.headers` exactly as returned, then pass the returned signed ID here.

```
https://api.gumroad.com/v2/media
```

#### Parameters:

- **url** (required unless signed_blob_id is provided) - A publicly reachable image URL. Gumroad downloads the file server-side.
- **signed_blob_id** (required unless url is provided) - A signed blob ID from a POST /v2/direct_uploads reservation made with purpose=media.
- **name** (optional) - Display name for the file. Defaults to the filename with its extension stripped.

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **media** *(object)* — The uploaded file
  - **id** *(string)* — The file's unique ID; pass to DELETE /media/:id
  - **name** *(string)* — The file's display name
  - **extension** *(string)* — The uppercased file extension, e.g. PNG. Derived from the filename, so a filename with no extension yields the filename itself
  - **file_size** *(number | null)* — Size in bytes; null if no file is attached
  - **url** *(string | null)* — Public CDN URL for the file — this is what you embed in a custom page
  - **status** *(object)* — Upload status; always { "type": "saved" } for a stored file
  - **file_group** *(string | null)* — Broad file category matched from the extension, e.g. 'image'; null when nothing matches. The match is a substring one, so a filename with no extension is matched against the whole name
  - **created_at** *(string)* — ISO 8601 timestamp of when the file was uploaded
- **message** *(string)* — Why the upload was rejected (present when success is false)

cURL example:

```
curl https://api.gumroad.com/v2/media \
  -d "access_token=ACCESS_TOKEN" \
  -d "url=https://example.com/logo.png" \
  -d "name=logo" \
  -X POST
```

Example response:

```
{
  "success": true,
  "media": {
    "id": "k7m2q9x4tb1zn6dw",
    "name": "logo",
    "extension": "PNG",
    "file_size": 18422,
    "url": "https://public-files.gumroad.com/abc123/logo.png",
    "status": { "type": "saved" },
    "file_group": "image",
    "created_at": "2026-03-01T12:00:00Z"
  }
}
```

### DELETE /media/:id

Deletes a file from the media library. Requires the `edit_profile` scope. The file leaves your library immediately and the hosted copy is queued for removal, so any page still embedding its URL will show a broken image once the purge runs.

```
https://api.gumroad.com/v2/media/:id
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **message** *(string)* — Confirmation, or why the request failed

cURL example:

```
curl https://api.gumroad.com/v2/media/k7m2q9x4tb1zn6dw \
  -d "access_token=ACCESS_TOKEN" \
  -X DELETE
```

Example response:

```
{
  "success": true,
  "message": "The file was deleted."
}
```
