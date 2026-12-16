export type Scheme = "light" | "dark";

export type Artifact =
  | { kind: "show"; spec: unknown }
  | { kind: "doc"; format: "markdown" | "html"; title?: string; content: string };

export type Theme = { scheme: Scheme; vars?: Record<string, string> };

/** What the host knows and the page does not: the reader's language (BCP 47) and the current time (epoch ms). */
export type Clock = { locale: string; now: number };

export type Payload = { artifact: Artifact; theme: Theme } & Clock;

export const DEFAULT_LOCALE = "en";

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

function parseArtifact(value: unknown): Artifact | null {
  if (!isRecord(value)) return null;
  if (value.kind === "show") return "spec" in value ? { kind: "show", spec: value.spec } : null;
  if (value.kind !== "doc") return null;
  const { format, title, content } = value;
  if (format !== "markdown" && format !== "html") return null;
  if (typeof content !== "string") return null;
  if (title !== undefined && typeof title !== "string") return null;
  return title === undefined
    ? { kind: "doc", format, content }
    : { kind: "doc", format, title, content };
}

function parseTheme(value: unknown): Theme | null {
  if (!isRecord(value)) return null;
  if (value.scheme !== "light" && value.scheme !== "dark") return null;
  const { scheme, vars } = value;
  if (vars === undefined) return { scheme };
  if (!isRecord(vars)) return null;
  const entries = Object.entries(vars);
  if (!entries.every(([, v]) => typeof v === "string")) return null;
  return { scheme, vars: Object.fromEntries(entries) as Record<string, string> };
}

function isLocale(value: unknown): value is string {
  if (typeof value !== "string" || value === "") return false;
  try {
    // Well-formed is enough: a tag the engine has no data for makes Intl fall back, and must not make the payload bad.
    return Intl.getCanonicalLocales(value).length > 0;
  } catch {
    return false;
  }
}

/** `locale` is a BCP 47 tag, `now` an ISO 8601 instant; both are optional (the page falls back to English and its own clock). */
function parseClock(value: Record<string, unknown>): Clock | null {
  const { locale, now } = value;
  if (locale !== undefined && !isLocale(locale)) return null;
  if (now !== undefined && (typeof now !== "string" || Number.isNaN(Date.parse(now)))) return null;
  return {
    locale: locale ?? DEFAULT_LOCALE,
    now: now === undefined ? Date.now() : Date.parse(now),
  };
}

/** Hand-written guard for what the host sends to `window.iris.render`; `null` = not a payload. */
export function parsePayload(value: unknown): Payload | null {
  if (!isRecord(value)) return null;
  const artifact = parseArtifact(value.artifact);
  const theme = parseTheme(value.theme);
  const clock = parseClock(value);
  return artifact && theme && clock ? { artifact, theme, ...clock } : null;
}
