import { Elysia } from "elysia";
import { configured, MemoError } from "../memo/errors.js";
import { modelName, PRESET_EFFORTS, type ModelCatalog, type Presets } from "../memo/presets.js";
import { log } from "../telemetry/log.js";
import type { deviceAuth } from "./auth.js";
import { PresetList, PresetReplaceBody } from "./schemas.js";

/**
 * `/presets`: the model presets a memo can ask for (`preset` on `POST /memos`, `/memos/text` and `/memos/:id/complete`), and the
 * replacement of that list. Empty when none are configured, so a client hides its picker; a preset never names its provider or key.
 */
export function presetRoutes(deps: {
  presets: Presets | undefined;
  models: (() => Promise<ModelCatalog>) | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { presets, models, auth } = deps;

  const catalog = async (): Promise<ModelCatalog> => {
    const read = configured(models, "Hermes");
    try {
      return await read();
    } catch (err) {
      log("presets.models_unreadable", { error: err instanceof Error ? err.name : "unknown" });
      throw new MemoError(
        "unavailable",
        "Hermes's model list cannot be read, so no model can be checked; try again",
      );
    }
  };

  /** The list with what can be chosen. A model list that cannot be read is named, never sent as empty. */
  const view = async (known?: ModelCatalog) => {
    if (!presets) return { items: [] };
    const listed = known ?? (await catalog().catch(() => undefined));
    return {
      items: presets.list(),
      efforts: [...PRESET_EFFORTS],
      ...(listed
        ? { models: listed.models.map((id) => ({ id, name: modelName(id) })) }
        : { modelsUnavailable: true as const }),
    };
  };

  return new Elysia({ prefix: "/presets" })
    .use(auth)
    .get("/", { response: { 200: PresetList } }, () => view())
    .put("/", { body: PresetReplaceBody, response: { 200: PresetList } }, async ({ body }) => {
      const list = configured(presets, "IRIS_MODEL_PRESETS");
      const listed = await catalog();
      list.replace(body.items, listed);
      log("presets.replaced", { count: body.items.length });
      return view(listed);
    })
    .delete("/", { response: { 200: PresetList } }, async () => {
      configured(presets, "IRIS_MODEL_PRESETS").reset();
      log("presets.reset");
      return view();
    });
}
