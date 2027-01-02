# Gumroad API: Files

Uploading a file is a four-step flow:

- Presign — get an upload ID and a presigned URL for each 100 MB part.
- Upload — `PUT` each part's bytes to its presigned URL and capture the `ETag` response header.
- Complete — finalize the upload by submitting the list of ETags.
- Attach — pass the `file_url` to `POST /v2/products` or `PUT /v2/products/:id`.

If an upload fails partway through, call /v2/files/abort to cancel it. Abort responses include a `status` field: `accepted` means S3 took the cancellation but parts still in flight may finish seconds later, and `already_gone` means S3 has no multipart session for this `upload_id`. Call abort again while you see `accepted`; stop when you see `already_gone`.

The CLI collapses all four steps into a single command and prints the canonical `file_url` you can attach to a product:

Gumroad CLI:

```
gumroad files upload ./course.pdf
```

### POST /files/presign

Start a multipart upload. Returns presigned URLs for each part. Requires the edit_products scope.

```
https://api.gumroad.com/v2/files/presign
```

#### Parameters:

- **filename** (e.g. course.pdf)
- **file_size** (in bytes; max 20 GB)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **upload_id** *(string)* — S3 multipart upload ID; pass to /files/complete
- **key** *(string)* — S3 object key for the uploaded file; pass to /files/complete
- **file_url** *(string)* — Canonical S3 URL ({S3_BASE_URL}attachments/{seller_external_id}/{guid}/original/{filename}); the S3 object isn't accessible until /files/complete finalizes the multipart upload
- **parts** *(array)* — One entry per 100 MB part; PUT the bytes for each part to its presigned_url
  - **part_number** *(integer)* — Sequential part number, starting at 1
  - **presigned_url** *(string)* — S3 presigned URL; expires after 900 seconds (15 minutes)

cURL example:

```
curl https://api.gumroad.com/v2/files/presign \
  -d "access_token=ACCESS_TOKEN" \
  -d "filename=course.pdf" \
  -d "file_size=104857600" \
  -X POST
```

Example response:

```
{
  "success": true,
  "upload_id": "ibZBv_75gd9o.uPYmGbJ5JjxqK4_VsP3...",
  "key": "attachments/A-m3CDDC5dlrSdKZp0RFhA==/9f2c1b7d6e4a/original/course.pdf",
  "file_url": "https://gumroad-specials.s3.amazonaws.com/attachments/A-m3CDDC5dlrSdKZp0RFhA==/9f2c1b7d6e4a/original/course.pdf",
  "parts": [
    { "part_number": 1, "presigned_url": "https://gumroad-specials.s3.amazonaws.com/...&partNumber=1&uploadId=..." }
  ]
}
```

### POST /files/complete

Finalize the multipart upload started by /v2/files/presign. Returns the final file_url. Requires the edit_products scope.

```
https://api.gumroad.com/v2/files/complete
```

#### Parameters:

- **upload_id** (returned by /files/presign)
- **key** (returned by /files/presign)
- **parts** (array of { part_number, etag })

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **file_url** *(string)* — Pass this as files[][url] when attaching to a product

cURL example:

```
curl https://api.gumroad.com/v2/files/complete \
  -d "access_token=ACCESS_TOKEN" \
  -d "upload_id=ibZBv_75gd9o.uPYmGbJ5JjxqK4_VsP3..." \
  -d "key=attachments/A-m3CDDC5dlrSdKZp0RFhA==/9f2c1b7d6e4a/original/course.pdf" \
  -d "parts[][part_number]=1" \
  -d 'parts[][etag]="9b2cf535f27731c974343645a3985328"' \
  -X POST
```

Gumroad CLI (replay from recovery manifest):

```
gumroad files complete --recovery err.json
```

Example response:

```
{
  "success": true,
  "file_url": "https://gumroad-specials.s3.amazonaws.com/attachments/A-m3CDDC5dlrSdKZp0RFhA==/9f2c1b7d6e4a/original/course.pdf"
}
```

- **Don't retry this call.** The `upload_id` works only once. If you lose the response, start a fresh upload with `/v2/files/presign` and use the new `file_url`.

### POST /files/abort

Cancel a multipart upload started by /v2/files/presign. Requires the edit_products scope.

```
https://api.gumroad.com/v2/files/abort
```

#### Parameters:

- **upload_id** (returned by /files/presign)
- **key** (returned by /files/presign)

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **status** *(string)* — accepted if S3 took the cancellation on this call (parts still in flight may finish seconds later); already_gone if S3 has no multipart session for this upload_id

cURL example:

```
curl https://api.gumroad.com/v2/files/abort \
  -d "access_token=ACCESS_TOKEN" \
  -d "upload_id=ibZBv_75gd9o.uPYmGbJ5JjxqK4_VsP3..." \
  -d "key=attachments/A-m3CDDC5dlrSdKZp0RFhA==/9f2c1b7d6e4a/original/course.pdf" \
  -X POST
```

Gumroad CLI:

```
gumroad files abort \
  --upload-id ibZBv_75gd9o.uPYmGbJ5JjxqK4_VsP3... \
  --key attachments/A-m3CDDC5dlrSdKZp0RFhA==/9f2c1b7d6e4a/original/course.pdf
```

Example response:

```
{
  "success": true,
  "status": "accepted"
}
```

Loop on `status`: while it's `accepted`, keep calling abort; when it's `already_gone`, stop. `already_gone` only tells you S3 has no multipart session for this `upload_id` — it does not distinguish "fully cancelled" from "finalized by a racing `/v2/files/complete`". To avoid ambiguity, don't issue abort and complete for the same upload concurrently.

### Attaching to a product

Pass the `file_url` from `/v2/files/complete` as `files[][url]` on `POST /v2/products` or `PUT /v2/products/:id`. The attach step rejects URLs that don't start with your seller prefix.

Attach on create (POST /v2/products):

```
curl https://api.gumroad.com/v2/products \
  -d "access_token=ACCESS_TOKEN" \
  -d "native_type=digital" \
  -d "name=My product" \
  -d "price=500" \
  -d "files[][url]=FILE_URL" \
  -X POST
```

Gumroad CLI (upload + attach in one call):

```
gumroad products create --type digital \
  --name "My product" \
  --price 5.00 \
  --file ./course.pdf
```

- **`files` on `PUT /v2/products/:id` is a full replacement** — any file you omit is deleted. To keep an existing file, resubmit its `id` along with its current canonical `file_url`. Entries without a `url` are dropped (and the file they point to is deleted).

New files may include a client `id` or `external_id` (the CLI uses `cli-upload-…`). A successful PUT then returns top-level `file_id_mappings` from that client id to the canonical ProductFile id. The key is omitted when nothing remapped.

Attach on update (PUT /v2/products/:id) — preserve existing files:

```
curl https://api.gumroad.com/v2/products/PRODUCT_ID \
  -d "access_token=ACCESS_TOKEN" \
  -d "files[][id]=EXISTING_FILE_ID_1" \
  -d "files[][url]=EXISTING_FILE_URL_1" \
  -d "files[][id]=EXISTING_FILE_ID_2" \
  -d "files[][url]=EXISTING_FILE_URL_2" \
  -d "files[][external_id]=cli-upload-1" \
  -d "files[][url]=NEW_FILE_URL" \
  -X PUT
```

Example response (truncated):

```
{
  "success": true,
  "file_id_mappings": { "cli-upload-1": "NEW_FILE_ID" }
}
```

Gumroad CLI (append a file, keep existing attachments):

```
gumroad products update PRODUCT_ID --file ./course.pdf
```

Save the canonical `file_url` on your side. `GET /v2/products/:id` returns a time-limited signed download URL, not the canonical URL, so you can't recover it from a read. Changing a file's `display_name` rewrites its canonical URL asynchronously — avoid renaming uploaded files through the API, and if you do, refresh your stored URL out of band.
