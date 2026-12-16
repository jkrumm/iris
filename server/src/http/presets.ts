import { Elysia } from "elysia";
import type { Presets } from "../memo/presets.js";
import type { deviceAuth } from "./auth.js";
import { PresetList } from "./schemas.js";

/**
 * `GET /presets`: the model presets a memo can ask for (`preset` on `POST /memos`, `/memos/text` and `/memos/:id/complete`). Empty
 * when none are configured, so a client hides its picker; a preset never names its provider, model or key.
 */
export function presetRoutes(deps: {
  presets: Presets | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { presets, auth } = deps;
  return new Elysia({ prefix: "/presets" })
    .use(auth)
    .get("/", { response: { 200: PresetList } }, () => ({ items: presets?.list() ?? [] }));
}
