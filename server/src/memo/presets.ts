import { z } from "zod";

/** Hermes's reasoning-effort ladder below `ultra`: what a preset may ask for. */
export const PRESET_EFFORTS = ["low", "medium", "high", "xhigh", "max"] as const;
export type PresetEffort = (typeof PRESET_EFFORTS)[number];

/** The most presets one server offers: the picker is a short list, not a model catalogue. */
export const MAX_PRESETS = 5;

const ModelPresetConfig = z.strictObject({
  id: z
    .string()
    .regex(/^[a-z0-9][a-z0-9_-]{0,31}$/, "must be 1 to 32 characters of a-z, 0-9, _ or -"),
  label: z.string().min(1).max(20),
  detail: z.string().min(1).max(60),
  provider: z.string().min(1).max(80).optional(),
  model: z.string().min(1).max(120).optional(),
  effort: z.enum(PRESET_EFFORTS).optional(),
  default: z.boolean().optional(),
});

/**
 * `IRIS_MODEL_PRESETS`: 1 to `MAX_PRESETS` presets with unique ids and exactly one default. Switching a running conversation
 * to another preset locks its model on the Hermes session, which needs a model, so every preset of a list of two or more names one.
 */
const ModelPresetsConfig = z
  .array(ModelPresetConfig)
  .min(1)
  .max(MAX_PRESETS)
  .superRefine((presets, ctx) => {
    const defaults = presets.filter((preset) => preset.default === true).length;
    if (defaults !== 1) {
      ctx.addIssue({
        code: "custom",
        message: `exactly one preset must set "default": true (found ${defaults})`,
      });
    }
    const seen = new Set<string>();
    for (const [index, preset] of presets.entries()) {
      if (seen.has(preset.id)) {
        ctx.addIssue({
          code: "custom",
          path: [index, "id"],
          message: `duplicate id "${preset.id}"`,
        });
      }
      seen.add(preset.id);
      if (presets.length > 1 && preset.model === undefined) {
        ctx.addIssue({
          code: "custom",
          path: [index, "model"],
          message:
            "a preset in a list of several must name a model, or a switch to it cannot be made",
        });
      }
    }
  });

export type ModelPreset = z.infer<typeof ModelPresetConfig>;

/** What a preset asks Hermes for: nothing of it is shown to a client. */
export interface PresetRequest {
  provider?: string;
  model?: string;
  effort?: PresetEffort;
}

/** The wire shape of `GET /v1/presets`: never the provider, the model or a key name. */
export interface PresetView {
  id: string;
  label: string;
  detail: string;
  default: boolean;
}

/** The configured presets: the one place an id becomes a Hermes request. */
export interface Presets {
  readonly default: ModelPreset;
  list(): PresetView[];
  /** The preset named `id`, else undefined. */
  get(id: string | null | undefined): ModelPreset | undefined;
  /** The preset named `id`; the default for none (`fellBack: false`) or for an unknown id (`fellBack: true`: log it). */
  resolve(id: string | null | undefined): { preset: ModelPreset; fellBack: boolean };
}

/** The Hermes request of a preset: only what it names. */
export function requestOf(preset: ModelPreset): PresetRequest {
  return {
    ...(preset.provider !== undefined && { provider: preset.provider }),
    ...(preset.model !== undefined && { model: preset.model }),
    ...(preset.effort !== undefined && { effort: preset.effort }),
  };
}

/**
 * Parses `IRIS_MODEL_PRESETS`. Throws an Error that names the problem, so a bad value fails the boot instead of a turn.
 * Empty or whitespace means no presets.
 */
export function parsePresets(raw: string | undefined): readonly ModelPreset[] | undefined {
  if (raw === undefined || raw.trim() === "") return undefined;
  let json: unknown;
  try {
    json = JSON.parse(raw);
  } catch {
    throw new Error("IRIS_MODEL_PRESETS is not valid JSON");
  }
  const parsed = ModelPresetsConfig.safeParse(json);
  if (parsed.success) return parsed.data;
  const problems = parsed.error.issues.map((issue) => {
    const path = issue.path.join(".");
    return path === "" ? issue.message : `${path}: ${issue.message}`;
  });
  throw new Error(`IRIS_MODEL_PRESETS is invalid: ${problems.join("; ")}`);
}

export function createPresets(config: readonly ModelPreset[]): Presets {
  const byId = new Map(config.map((preset) => [preset.id, preset]));
  const fallback = config.find((preset) => preset.default === true) ?? config[0];
  if (fallback === undefined) throw new Error("IRIS_MODEL_PRESETS has no preset");
  const get = (id: string | null | undefined) => (id == null ? undefined : byId.get(id));
  return {
    default: fallback,
    list: () =>
      config.map((preset) => ({
        id: preset.id,
        label: preset.label,
        detail: preset.detail,
        default: preset === fallback,
      })),
    get,
    resolve(id) {
      const found = get(id);
      if (found) return { preset: found, fellBack: false };
      return { preset: fallback, fellBack: id != null };
    },
  };
}
