import { z } from "zod";
import { log } from "../telemetry/log.js";
import { MemoError } from "./errors.js";

/** Hermes's reasoning-effort ladder below `ultra`: what a preset may ask for. */
export const PRESET_EFFORTS = ["low", "medium", "high", "xhigh", "max"] as const;
export type PresetEffort = (typeof PRESET_EFFORTS)[number];

/** The most presets one server offers: the picker is a short list, not a model catalogue. */
const MAX_PRESETS = 5;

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

/** One preset as `GET /v1/presets` shows it: never the provider or a key name. */
export interface PresetView {
  id: string;
  label: string;
  detail: string;
  default: boolean;
  model?: string;
  modelName?: string;
  effort?: PresetEffort;
}

/** One entry of a replaced list (`PUT /v1/presets`): no `id` makes a new entry. */
export interface PresetChoice {
  id?: string | undefined;
  model: string;
  effort: PresetEffort;
  default?: boolean | undefined;
}

/** What Hermes lists for the provider it runs on: the only models a preset may be given. */
export interface ModelCatalog {
  provider: string;
  models: string[];
}

/** Where the replaced list survives a restart. */
export interface PresetStore {
  load(): string | null;
  save(list: string): void;
  clear(): void;
}

/** The name a client shows for a model id: `claude-sonnet-5-6` is "Sonnet 5.6"; an id of another shape is shown as it is. */
export function modelName(model: string): string {
  const parts = /^claude-([a-z]+)-(\d{1,2})(?:-(\d{1,2}))?(?:-\d{8})?$/.exec(model);
  if (!parts) return model;
  const [, family = "", major, minor] = parts;
  const version = minor === undefined ? major : `${major}.${minor}`;
  return `${family.charAt(0).toUpperCase()}${family.slice(1)} ${version}`;
}

/** The presets in force: the one place an id becomes a Hermes request. */
export interface Presets {
  readonly default: ModelPreset;
  list(): PresetView[];
  /** The preset `IRIS_MODEL_PRESETS` configured under `id` (none: its default): what a session from before the run was stored ran on. */
  configured(id: string | null | undefined): ModelPreset | undefined;
  /** Replaces the list; throws `bad_request` and changes nothing when a check fails. */
  replace(choices: readonly PresetChoice[], catalog: ModelCatalog): void;
  /** Back to `IRIS_MODEL_PRESETS`. */
  reset(): void;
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
  throw new Error(`IRIS_MODEL_PRESETS is invalid: ${problemsOf(parsed.error)}`);
}

function problemsOf(error: z.ZodError): string {
  return error.issues
    .map((issue) => {
      const path = issue.path.join(".");
      return path === "" ? issue.message : `${path}: ${issue.message}`;
    })
    .join("; ");
}

/** The stored list, else undefined: one that no longer passes the checks is dropped, never a failed boot. */
function storedPresets(store: PresetStore | undefined): readonly ModelPreset[] | undefined {
  const raw = store?.load();
  if (raw == null) return undefined;
  try {
    return parsePresets(raw);
  } catch {
    log("presets.stored_invalid");
    return undefined;
  }
}

/** A changed entry is labelled by what it is; one whose model and effort stayed keeps its configured words. */
function entryOf(
  choice: PresetChoice,
  known: ModelPreset | undefined,
  provider: string,
): ModelPreset {
  const name = modelName(choice.model);
  const kept = known?.model === choice.model && known.effort === choice.effort;
  return {
    id: choice.id ?? `preset-${crypto.randomUUID().slice(0, 8)}`,
    label: kept ? known.label : `${name} · ${choice.effort}`.slice(0, 20),
    detail: kept ? known.detail : `${name}, effort ${choice.effort}`.slice(0, 60),
    provider,
    model: choice.model,
    effort: choice.effort,
    ...(choice.default === true && { default: true }),
  };
}

export function createPresets(configured: readonly ModelPreset[], store?: PresetStore): Presets {
  const defaultOf = (list: readonly ModelPreset[]) => {
    const found = list.find((preset) => preset.default === true) ?? list[0];
    if (found === undefined) throw new Error("IRIS_MODEL_PRESETS has no preset");
    return found;
  };
  const find = (list: readonly ModelPreset[], id: string) =>
    list.find((preset) => preset.id === id);
  const configuredDefault = defaultOf(configured);
  let current = storedPresets(store) ?? configured;
  const get = (id: string | null | undefined) => (id == null ? undefined : find(current, id));
  return {
    get default() {
      return defaultOf(current);
    },
    list() {
      const fallback = defaultOf(current);
      return current.map((preset) => ({
        id: preset.id,
        label: preset.label,
        detail: preset.detail,
        default: preset === fallback,
        ...(preset.model !== undefined && {
          model: preset.model,
          modelName: modelName(preset.model),
        }),
        ...(preset.effort !== undefined && { effort: preset.effort }),
      }));
    },
    get,
    resolve(id) {
      const found = get(id);
      if (found) return { preset: found, fellBack: false };
      return { preset: defaultOf(current), fellBack: id != null };
    },
    configured: (id) => (id == null ? configuredDefault : find(configured, id)),
    replace(choices, catalog) {
      const next = choices.map((choice) => {
        if (!catalog.models.includes(choice.model)) {
          throw new MemoError(
            "bad_request",
            `unknown model "${choice.model}"; Hermes offers: ${catalog.models.join(", ")}`,
          );
        }
        const known =
          choice.id === undefined
            ? undefined
            : (find(current, choice.id) ?? find(configured, choice.id));
        if (choice.id !== undefined && !known) {
          throw new MemoError(
            "bad_request",
            `unknown preset id "${choice.id}"; leave "id" out for a new entry`,
          );
        }
        return entryOf(choice, known, catalog.provider);
      });
      const parsed = ModelPresetsConfig.safeParse(next);
      if (!parsed.success) {
        throw new MemoError("bad_request", problemsOf(parsed.error));
      }
      store?.save(JSON.stringify(parsed.data));
      current = parsed.data;
    },
    reset() {
      store?.clear();
      current = configured;
    },
  };
}
