import { Elysia } from "elysia";
import type { MemoService } from "../memo/service.js";
import type { deviceAuth } from "./auth.js";
import { ArtifactList, ArtifactListQuery, ErrorBody } from "./schemas.js";

/** `/artifacts`: every reply artifact of the live memos, newest memo first (`GET /v1/artifacts`). */
export function artifactRoutes(deps: { memos: MemoService; auth: ReturnType<typeof deviceAuth> }) {
  const { memos, auth } = deps;

  return new Elysia({ prefix: "/artifacts" })
    .use(auth)
    .get(
      "/",
      { query: ArtifactListQuery, response: { 200: ArtifactList, 400: ErrorBody } },
      ({ query }) => {
        const page = memos.listArtifacts({
          ...(query.limit !== undefined && { limit: query.limit }),
          cursor: query.cursor,
          q: query.q,
        });
        return { items: page.artifacts, nextCursor: page.nextCursor };
      },
    );
}
