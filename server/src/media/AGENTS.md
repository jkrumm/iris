# server/src/media/ (uploaded images)

- `src/media/` holds uploaded images (`POST /v1/uploads`): the server inlines `iris-image:<id>` references as `data:` URLs when a document, ask or pin is read, so the web views keep their no-network rule. Reads inline, writes echo the references; an image is deleted by `Images.sweep` (run by the purger) once no document names it, so a new place that stores document text must be added to `media/referrers.ts` (a memo's pictures are one). Limits and rules: `docs/http-api.md` **Images in documents**.

