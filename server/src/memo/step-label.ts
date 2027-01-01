import { z } from "zod";
import { clipCodePoints } from "./memo.js";

/** A step of the agent's turn as clients see it: a tool it ran, or a line of its own between tools. */
export type StepState = "started" | "done" | "failed";

export interface ToolStep {
  /** 1-based position in the turn; a step's later states carry the same number. */
  step: number;
  /** The Iris action name (`actionOf`), or `commentary` for the agent's own words between tools. */
  tool: string;
  state: StepState;
  title: string;
  /** At most `STEP_DETAIL_MAX` code points. Never a path, argument value, token or key. */
  detail?: string;
  /** How long the tool ran, from its `tool.started` to its `tool.completed` or `tool.failed`; absent while it runs. */
  ms?: number;
}

/** The most steps a memo stores; a longer turn still streams every step live. */
export const STEPS_MAX = 60;
/** Longest title and detail, in code points. */
export const STEP_DETAIL_MAX = 80;

/** Plain words for a known call: `match` is a word-wise prefix of the call's subject (the command's program and subcommands, the query, the hosts); absent, it takes every call of the tool. */
const LabelRules = z
  .array(
    z.object({
      tool: z.string().trim().min(1),
      match: z.string().trim().min(1).optional(),
      title: z.string().trim().min(1).max(60),
    }),
  )
  .max(200);
export type ToolLabelRule = z.infer<typeof LabelRules>[number];

/** `IRIS_TOOL_LABELS`: JSON of `{tool, match?, title}`, first match wins. Unset or empty: no rules. A bad value throws. */
export function parseToolLabels(raw: string | undefined): ToolLabelRule[] {
  if (raw === undefined || raw.trim() === "") return [];
  let json: unknown;
  try {
    json = JSON.parse(raw);
  } catch {
    throw new Error("IRIS_TOOL_LABELS is not JSON");
  }
  const parsed = LabelRules.safeParse(json);
  if (!parsed.success) {
    const issue = parsed.error.issues[0];
    const where = issue?.path.join(".") ?? "";
    throw new Error(`IRIS_TOOL_LABELS: ${where} ${issue?.message ?? ""}`.trim());
  }
  return parsed.data;
}

// ── Redaction ────────────────────────────────────────────────────────────────

const REDACTED = "[redacted]";
/**
 * Runs first: its scheme and value go together, before a later rule breaks the value up. A scheme within the next words
 * (`=== "Basic …`, `use Bearer …`) takes its value along.
 */
const AUTHORIZATION_PATTERN =
  /\bauthorization\s*[:=]\s*(?:(?:\S+\s+){0,2}?\S*\b(?:basic|bearer)\s+\S+|\S+(?:\s+\S+)?)/gi;
const SECRET_PATTERNS: RegExp[] = [
  /\bbearer\s+[A-Za-z0-9._~+/=-]{8,}/gi,
  /[\w-]*(?:token|secret|passw(?:or)?d|pwd|api[_-]?key|apikey|access[_-]?key|private[_-]?key|credential)s?\s*[=:]\s*\S+/gi,
  /\b(?:sk|pk|rk)-[A-Za-z0-9_-]{8,}/g,
  /\bgh[pousr]_[A-Za-z0-9]{16,}/g,
  /\bgithub_pat_\w{20,}/g,
  /\bxox[abprs]-[\w-]{10,}/g,
  /\bAKIA[0-9A-Z]{16}\b/g,
  /\beyJ[\w-]{8,}\.[\w-]{8,}(?:\.[\w-]*)?/g,
  /\bop:\/\/\S+/g,
  /\/\/[^/\s:@]+:[^/\s@]+@/g,
  /[?&](?:token|key|secret|password|sig|signature|api_key|access_token)=[^&\s]+/gi,
  /\b[0-9a-f]{32,}\b/gi,
  // A long mixed run of letters and digits is a key or an id, never a word.
  /\b(?=[A-Za-z0-9+/_-]*\d)(?=[A-Za-z0-9+/_-]*[A-Za-z])[A-Za-z0-9+/_-]{24,}\b/g,
];

/** "Basic" is also a word: what follows it is redacted only with a digit, one of `+/=` or a change from lower to upper case. */
const BASIC_PATTERN = /\bbasic\s+([A-Za-z0-9._~+/=-]{8,})/gi;
const CREDENTIAL_SIGN = /[0-9+/=]|[a-z][A-Z]/;

/** Replaces whatever looks like a token, key, password or Authorization value. */
export function scrub(text: string): string {
  const authorized = text.replace(AUTHORIZATION_PATTERN, REDACTED);
  const basic = authorized.replace(BASIC_PATTERN, (match, value: string) =>
    CREDENTIAL_SIGN.test(value) ? REDACTED : match,
  );
  return SECRET_PATTERNS.reduce((out, pattern) => out.replace(pattern, REDACTED), basic);
}

const clean = (text: string, max: number): string => clipCodePoints(scrub(text).trim(), max);

// ── The terminal command ─────────────────────────────────────────────────────

interface Word {
  text: string;
  /** Unquoted and free of `$` and backticks: safe to name. */
  plain: boolean;
}

/** Splits a shell line into statements of words. Stops at a heredoc: everything after `<<` is a script, not a command. */
function statementsOf(command: string): Word[][] {
  const statements: Word[][] = [];
  let words: Word[] = [];
  let word = "";
  let plain = true;
  let inWord = false;
  const endWord = () => {
    if (inWord) words.push({ text: word, plain });
    word = "";
    plain = true;
    inWord = false;
  };
  const endStatement = () => {
    endWord();
    if (words.length > 0) statements.push(words);
    words = [];
  };
  for (let i = 0; i < command.length; i++) {
    const c = command.charAt(i);
    if (c === "'" || c === '"') {
      inWord = true;
      plain = false;
      for (i++; i < command.length && command.charAt(i) !== c; i++) {
        if (c === '"' && command.charAt(i) === "\\") i++;
        word += command.charAt(i);
      }
    } else if (c === "\\") {
      inWord = true;
      plain = false;
      i++;
      word += command.charAt(i);
    } else if (c === "<" && command.charAt(i + 1) === "<") {
      endStatement();
      return statements;
    } else if (c === "&" && command.charAt(i - 1) === ">") {
      // The `&` of `2>&1` is part of a redirection, not a separator.
      inWord = true;
      word += c;
    } else if (c === ";" || c === "|" || c === "&" || c === "\n") {
      endStatement();
      if ((c === "|" || c === "&") && command.charAt(i + 1) === c) i++;
    } else if (c === " " || c === "\t" || c === "(" || c === ")" || c === "{" || c === "}") {
      endWord();
    } else {
      inWord = true;
      if (c === "$" || c === "`") plain = false;
      word += c;
    }
  }
  endStatement();
  return statements;
}

const ASSIGNMENT = /^[A-Za-z_][A-Za-z0-9_]*=/;
const WRAPPERS = new Set(["env", "time", "nohup", "command", "exec", "noglob", "builtin"]);
const KEYWORD_OPENERS = new Set([
  "for",
  "while",
  "until",
  "if",
  "case",
  "select",
  "done",
  "fi",
  "esac",
]);
const KEYWORD_PREFIXES = new Set(["do", "then", "else", "elif", "!"]);
/** Commands that set the scene for the one that matters: `cd x && builder read flow` is about `builder`. */
const SETUP = new Set([
  "cd",
  "pushd",
  "popd",
  "mkdir",
  "echo",
  "printf",
  "export",
  "set",
  "unset",
  "true",
  "false",
  ":",
  "source",
  ".",
  "test",
  "[",
  "[[",
  "sleep",
  "wait",
  "read",
  "trap",
  "umask",
  "alias",
]);
/** Programs whose next words are files, patterns or code, not subcommands. */
const NO_SUBCOMMANDS = new Set([
  "cat",
  "head",
  "tail",
  "ls",
  "sed",
  "awk",
  "grep",
  "rg",
  "find",
  "fd",
  "cp",
  "mv",
  "rm",
  "touch",
  "python",
  "python3",
  "node",
  "bun",
  "bash",
  "sh",
  "zsh",
  "jq",
  "wc",
  "sort",
  "cut",
  "tr",
  "diff",
  "tee",
  "xargs",
  "open",
  "less",
  "stat",
  "du",
  "ln",
  "chmod",
  "tar",
  "unzip",
  "sqlite3",
  "ssh",
  "scp",
  "curl",
  "wget",
  "file",
  "tree",
  "date",
  "which",
  "realpath",
  "basename",
  "dirname",
]);
/** A subcommand is a lower-case word: no digit, so no id, number or key can pass for one. */
const SUBCOMMAND = /^[a-z][a-z-]{0,23}$/;
const SUBCOMMANDS_MAX = 2;

/** The program and its first subcommands, or null when the line holds no command a person could name. */
function commandLabel(command: string): string | null {
  const candidates: { program: string; rest: Word[] }[] = [];
  for (const words of statementsOf(command)) {
    let at = 0;
    for (;;) {
      const word = words[at];
      if (word === undefined) break;
      if (KEYWORD_PREFIXES.has(word.text) || (word.plain && WRAPPERS.has(word.text))) at++;
      else if (word.plain && ASSIGNMENT.test(word.text)) at++;
      else if (word.plain && word.text === "timeout") at += 2;
      else break;
    }
    const first = words[at];
    if (first === undefined || !first.plain || KEYWORD_OPENERS.has(first.text)) continue;
    const program = first.text.split("/").at(-1) ?? "";
    if (!/^[A-Za-z][\w.+-]{0,31}$/.test(program)) continue;
    candidates.push({ program, rest: words.slice(at + 1) });
  }
  const chosen = candidates.find((c) => !SETUP.has(c.program)) ?? candidates[0];
  if (chosen === undefined) return null;
  const parts = [chosen.program];
  if (!NO_SUBCOMMANDS.has(chosen.program)) {
    for (const word of chosen.rest) {
      if (parts.length > SUBCOMMANDS_MAX || !word.plain || !SUBCOMMAND.test(word.text)) break;
      parts.push(word.text);
    }
  }
  return parts.join(" ");
}

// ── What a tool call is called ───────────────────────────────────────────────

export interface ToolCall {
  /** Hermes's own name for the tool (`tool_name` of its frames). */
  raw: string;
  /** The Iris action name (`actionOf`): `raw`, or the skill's name for a `skill_view`. */
  tool: string;
  args?: unknown;
  /** Hermes's own one-line summary of the call, used only where `args` has nothing. */
  preview?: string | null | undefined;
}

const argOf = (args: unknown, key: string): unknown =>
  typeof args === "object" && args !== null ? (args as Record<string, unknown>)[key] : undefined;

const nonBlank = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim() !== "" ? value : undefined;

const PAGE_TOOLS = new Set(["web_extract", "web_crawl", "browser_navigate"]);

/** The tool's name in words: `execute_code` becomes "Execute code". */
function wordsOf(tool: string): string {
  const spaced = tool.replace(/[_\-.]+/g, " ").trim();
  return spaced === "" ? "Tool" : spaced.charAt(0).toUpperCase() + spaced.slice(1);
}

/** The hosts of the pages a call reads, in order, without credentials, path or query. */
function hostsOf(args: unknown, preview: string | null | undefined): string | undefined {
  const urls = [argOf(args, "urls"), argOf(args, "url")]
    .flat()
    .filter((u): u is string => typeof u === "string");
  if (urls.length === 0 && preview) urls.push(preview);
  const hosts: string[] = [];
  for (const url of urls) {
    const candidate = /^[a-z][a-z0-9+.-]*:\/\//i.test(url) ? url : `https://${url}`;
    if (!URL.canParse(candidate)) continue;
    const { hostname } = new URL(candidate);
    if (hostname !== "" && !hosts.includes(hostname)) hosts.push(hostname);
  }
  return hosts.length > 0 ? hosts.join(", ") : undefined;
}

interface Described {
  /** The title when no rule names the call. */
  title: string;
  /** What the title leaves out. */
  detail?: string;
  /** What a rule's `match` tests: the command's program and subcommands, the query, the hosts, the skill's name. */
  subject?: string;
  /** The title is the subject (a command), so a rule's plain words push it to the detail. */
  subjectIsTitle?: boolean;
}

function describe(call: ToolCall): Described {
  const { raw, tool, args, preview } = call;
  if (raw === "terminal") {
    const label = commandLabel(nonBlank(argOf(args, "command")) ?? preview ?? "");
    return label === null
      ? { title: wordsOf(raw) }
      : { title: label, subject: label, subjectIsTitle: true };
  }
  if (raw === "web_search") {
    const query = nonBlank(argOf(args, "query")) ?? nonBlank(preview);
    return { title: "Web search", ...(query && { detail: query, subject: query }) };
  }
  if (PAGE_TOOLS.has(raw)) {
    const hosts = hostsOf(args, preview);
    return { title: "Read page", ...(hosts && { detail: hosts, subject: hosts }) };
  }
  if (raw === "skill_view") return { title: "Read skill", detail: tool, subject: tool };
  return { title: wordsOf(tool), subject: tool };
}

const matches = (rule: ToolLabelRule, tool: string, subject: string | undefined): boolean => {
  if (rule.tool !== tool) return false;
  if (rule.match === undefined) return true;
  if (subject === undefined) return false;
  return subject === rule.match || subject.startsWith(`${rule.match} `);
};

/**
 * Title and detail of a tool call, made by rules, never by a model: the program and first subcommands of a terminal command (no
 * `cd`, variables, flag values or paths), the query of a web search, the host of a page, a skill's name, anything else the tool's
 * name in words. A configured rule replaces the title with its plain words and moves what it replaced into the detail. Everything
 * is scrubbed of what looks like a secret and cut to `STEP_DETAIL_MAX`.
 */
export function labelOf(
  call: ToolCall,
  rules: readonly ToolLabelRule[] = [],
): Pick<ToolStep, "title" | "detail"> {
  const described = describe(call);
  const rule = rules.find((r) => matches(r, call.tool, described.subject));
  const title = rule?.title ?? described.title;
  const source = rule && described.subjectIsTitle ? described.title : described.detail;
  const detail = source === undefined ? "" : clean(source, STEP_DETAIL_MAX);
  return { title: clean(title, STEP_DETAIL_MAX), ...(detail !== "" && { detail }) };
}

// ── The turn's steps ─────────────────────────────────────────────────────────

export interface StepTracker {
  /** A tool started; null for a call that is no step (`call` null: the `iris` skill every turn opens with), which still holds its place for the completion. */
  start(params: { raw: string; call: ToolCall | null }): ToolStep | null;
  /** A tool ended: closes the oldest open step of that `raw` name (Hermes's frames name no call, so parallel calls of one tool close in start order). */
  end(params: { raw: string; failed: boolean }): ToolStep | null;
  /** The agent's own words between tools, as a step that is done at once. */
  comment(words: string): ToolStep | null;
  /** The first `STEPS_MAX` steps with the state each reached; a call that never reported an end finished with the turn. */
  steps(): ToolStep[];
}

export function createStepTracker(
  opts: { rules?: readonly ToolLabelRule[]; now?: () => number } = {},
): StepTracker {
  const rules = opts.rules ?? [];
  const now = opts.now ?? (() => performance.now());
  const all: ToolStep[] = [];
  const open = new Map<string, ({ step: ToolStep; at: number } | null)[]>();
  let last = 0;

  return {
    start({ raw, call }) {
      const queue = open.get(raw) ?? [];
      open.set(raw, queue);
      if (call === null) {
        queue.push(null);
        return null;
      }
      const step: ToolStep = {
        step: ++last,
        tool: call.tool,
        state: "started",
        ...labelOf(call, rules),
      };
      all.push(step);
      queue.push({ step, at: now() });
      return { ...step };
    },
    end({ raw, failed }) {
      const entry = open.get(raw)?.shift();
      if (!entry) return null;
      entry.step.state = failed ? "failed" : "done";
      entry.step.ms = Math.max(0, Math.round(now() - entry.at));
      return { ...entry.step };
    },
    comment(words) {
      const title = clean(words.replace(/\s+/g, " "), STEP_DETAIL_MAX);
      if (title === "") return null;
      const step: ToolStep = { step: ++last, tool: "commentary", state: "done", title };
      all.push(step);
      return { ...step };
    },
    steps() {
      return all
        .slice(0, STEPS_MAX)
        .map((s) => ({ ...s, state: s.state === "started" ? ("done" as const) : s.state }));
    },
  };
}
