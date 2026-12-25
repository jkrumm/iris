#!/usr/bin/env bun
/**
 * TestFlight's "What to Test": sets the text of one uploaded build through the App Store Connect API (the Team key, as testflight-crashes.ts).
 *
 *   bun scripts/testflight-notes.ts --version <0.MINOR.PATCH> --build <CFBundleVersion> --file <text file>
 *
 * A build is visible a few minutes after the upload and takes its text once its processing state is VALID, so this waits for that
 * (TESTFLIGHT_NOTES_WAIT_MIN, default 15). Exit 0 set, 1 not set (the build itself is untouched), 2 usage. The key comes from
 * `op://mini/apple-developer/asc-*` through `secrets-run`; the JWT lives in memory.
 */
import { readFileSync } from "node:fs";
import { parseArgs } from "node:util";
import { createJwt, normalizePem, type AscCredentials } from "./testflight-crashes";

const BUNDLE_ID = "com.jkrumm.iris";
const ASC_BASE_URL = "https://api.appstoreconnect.apple.com";
const SECRET_ITEM = "op://mini/apple-developer";
const LOCALE = "en-US";
const POLL_MS = 30_000;
const REQUEST_TIMEOUT_MS = 30_000;

type Json = Record<string, unknown>;
const record = (value: unknown): Json =>
  typeof value === "object" && value !== null ? (value as Json) : {};
const text = (value: unknown) => (typeof value === "string" ? value : "");
const rows = (body: Json): Json[] => (Array.isArray(body["data"]) ? body["data"].map(record) : []);

export type Ports = {
  /** One authenticated request; throws on a non-2xx answer. */
  request(method: string, path: string, body?: Json): Promise<Json>;
  sleep(ms: number): Promise<void>;
};

/** Sets the "What to Test" text of the build once it is processed; returns what it did. Throws when the build never shows up valid. */
export async function setWhatToTest({
  ports,
  version,
  build,
  whatsNew,
  waitMs,
  pollMs = POLL_MS,
}: {
  ports: Ports;
  version: string;
  build: string;
  whatsNew: string;
  waitMs: number;
  pollMs?: number;
}): Promise<"created" | "updated"> {
  const appId = text(
    rows(await ports.request("GET", `/v1/apps?filter[bundleId]=${BUNDLE_ID}`))[0]?.["id"],
  );
  if (!appId) throw new Error(`App Store Connect has no app ${BUNDLE_ID}`);
  const query =
    `/v1/builds?filter[app]=${appId}&filter[version]=${encodeURIComponent(build)}` +
    `&filter[preReleaseVersion.version]=${encodeURIComponent(version)}&limit=1`;
  let waited = 0;
  let state = "not listed yet";
  for (;;) {
    const found = rows(await ports.request("GET", query))[0];
    state = found ? text(record(found["attributes"])["processingState"]) : state;
    if (found && state === "VALID") {
      const buildId = text(found["id"]);
      const existing = rows(
        await ports.request("GET", `/v1/builds/${buildId}/betaBuildLocalizations`),
      ).find((row) => text(record(row["attributes"])["locale"]) === LOCALE);
      if (existing) {
        await ports.request("PATCH", `/v1/betaBuildLocalizations/${text(existing["id"])}`, {
          data: {
            type: "betaBuildLocalizations",
            id: text(existing["id"]),
            attributes: { whatsNew },
          },
        });
        return "updated";
      }
      await ports.request("POST", "/v1/betaBuildLocalizations", {
        data: {
          type: "betaBuildLocalizations",
          attributes: { locale: LOCALE, whatsNew },
          relationships: { build: { data: { type: "builds", id: buildId } } },
        },
      });
      return "created";
    }
    if (waited >= waitMs)
      throw new Error(
        `build ${version} (${build}) is ${state} after ${Math.round(waitMs / 60_000)} min`,
      );
    await ports.sleep(pollMs);
    waited += pollMs;
  }
}

async function secret(field: string): Promise<string> {
  const proc = Bun.spawn(["secrets-run", "read", `${SECRET_ITEM}/${field}`], {
    stdout: "pipe",
    stderr: "pipe",
  });
  const [out, code] = await Promise.all([new Response(proc.stdout).text(), proc.exited]);
  if (code !== 0)
    throw new Error(`secrets-run read ${SECRET_ITEM}/${field} failed (make secrets-seed)`);
  return out.trim();
}

export function livePorts(credentials: AscCredentials, baseUrl: string): Ports {
  return {
    sleep: (ms) => Bun.sleep(ms),
    async request(method, path, body) {
      // A token per request: it lives ten minutes and the wait for processing can be longer.
      const token = createJwt(credentials, Math.floor(Date.now() / 1000));
      const response = await fetch(`${baseUrl}${path}`, {
        method,
        headers: {
          authorization: `Bearer ${token}`,
          ...(body ? { "content-type": "application/json" } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
        signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      });
      if (!response.ok)
        throw new Error(
          `App Store Connect answered ${response.status} for ${method} ${path.split("?")[0]}`,
        );
      return response.status === 204 ? {} : record(await response.json());
    },
  };
}

async function main(): Promise<number> {
  let values: { version?: string; build?: string; file?: string };
  try {
    ({ values } = parseArgs({
      args: Bun.argv.slice(2),
      options: { version: { type: "string" }, build: { type: "string" }, file: { type: "string" } },
      strict: true,
    }));
    if (!values.version || !values.build || !values.file)
      throw new Error("--version, --build and --file are required");
  } catch (error) {
    process.stderr.write(
      `${error instanceof Error ? error.message : String(error)}\nusage: bun scripts/testflight-notes.ts --version <v> --build <n> --file <text>\n`,
    );
    return 2;
  }
  try {
    const [keyId, issuerId, keyP8] = await Promise.all([
      secret("asc-key-id"),
      secret("asc-issuer-id"),
      secret("asc-key-p8"),
    ]);
    const waitMinutes = Number(process.env["TESTFLIGHT_NOTES_WAIT_MIN"] ?? "15");
    const result = await setWhatToTest({
      ports: livePorts(
        { keyId, issuerId, keyPem: normalizePem(keyP8) },
        process.env["ASC_BASE_URL"] ?? ASC_BASE_URL,
      ),
      version: values.version,
      build: values.build,
      whatsNew: readFileSync(values.file, "utf8").trim(),
      waitMs: waitMinutes * 60_000,
    });
    process.stdout.write(`  What to Test ${result} for ${values.version} (${values.build})\n`);
    return 0;
  } catch (error) {
    process.stderr.write(
      `  testflight-notes failed: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    return 1;
  }
}

if (import.meta.main) process.exit(await main());
