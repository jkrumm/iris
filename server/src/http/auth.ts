import { Elysia } from "elysia";
import { createHash, timingSafeEqual } from "node:crypto";

/** Parse `token=device,token=device` into a token → device-name map. Blank entries are skipped. */
export function parseDeviceTokens(raw: string): Map<string, string> {
  const tokens = new Map<string, string>();
  for (const pair of raw.split(",")) {
    const eq = pair.indexOf("=");
    if (eq <= 0) continue;
    const token = pair.slice(0, eq).trim();
    const device = pair.slice(eq + 1).trim();
    if (token && device) tokens.set(token, device);
  }
  return tokens;
}

const digest = (s: string) => createHash("sha256").update(s).digest();

/**
 * Resolve a bearer token to its device name. Every candidate is compared in constant time over
 * a SHA-256 digest, so differing lengths do not leak the token length.
 */
export function deviceForToken(tokens: Map<string, string>, token: string): string | null {
  const probe = digest(token);
  let device: string | null = null;
  for (const [known, name] of tokens) {
    if (timingSafeEqual(probe, digest(known))) device = name;
  }
  return device;
}

/** The device whose bearer token the request carries, or null. */
export function requestDevice(tokens: Map<string, string>, request: Request): string | null {
  const header = request.headers.get("authorization");
  const token = header?.startsWith("Bearer ") ? header.slice(7) : "";
  return token ? deviceForToken(tokens, token) : null;
}

/**
 * Bearer guard for `/v1/*`. The token lookup runs in `onTransform`, before schema validation, so an unauthenticated body
 * never reaches the validator. `resolve` only hands the device on to the handlers: it runs after validation, so it must
 * never be the guard. A body that fails to parse never gets this far; `httpErrors` answers that 401 too. (An `onParse`
 * guard is no option: Elysia honors a route's `parse: "none"` only when it is the first parse hook.) `as: "scoped"`
 * propagates the hooks to sibling plugins mounted after the guard.
 */
export function deviceAuth(tokens: Map<string, string>) {
  const identified = new WeakMap<Request, string>();

  return new Elysia({ name: "device-auth" })
    .onTransform({ as: "scoped" }, ({ request, status }) => {
      const device = requestDevice(tokens, request);
      if (!device) throw status(401, "Unauthorized");
      identified.set(request, device);
    })
    .resolve({ as: "scoped" }, ({ request, status }) => {
      const device = identified.get(request);
      if (!device) throw status(401, "Unauthorized");
      return { device };
    });
}
