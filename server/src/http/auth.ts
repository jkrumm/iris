import { matchToken, parseTokens, type NamedToken } from "basalt-server/tokens";
import { Elysia } from "elysia";

/**
 * Parse `token=device,token=device` into basalt-server's named tokens. Blank entries are skipped; an entry
 * `parseTokens` refuses throws with its position and never its value, so a typo fails the boot instead of locking
 * one device out.
 */
export function parseDeviceTokens(raw: string): NamedToken[] {
  const pairs = raw.split(",").filter((pair) => pair.trim() !== "");
  if (pairs.length === 0) return [];
  const entries = pairs.map((pair) => {
    const eq = pair.indexOf("=");
    const device = pair.slice(eq + 1).trim();
    // `:` alone is an empty name, which is refused. So is a pair without `=`, and a `:` in a device name would move the cut.
    if (eq < 0 || device.includes(":")) return ":";
    return `${device}:${pair.slice(0, eq).trim()}`;
  });
  return parseTokens(entries.join(","), "IRIS_DEVICE_TOKENS");
}

/** Resolve a bearer token to its device name, in constant time. */
export function deviceForToken(tokens: NamedToken[], token: string): string | null {
  return matchToken(tokens, token) ?? null;
}

/** The device whose bearer token the request carries, or null. */
export function requestDevice(tokens: NamedToken[], request: Request): string | null {
  const header = request.headers.get("authorization");
  const token = header?.startsWith("Bearer ") ? header.slice(7) : "";
  return token ? deviceForToken(tokens, token) : null;
}

/**
 * Bearer guard for `/v1/*`. The token lookup runs in `onTransform`, before schema validation, so an unauthenticated body
 * never reaches the validator. `derive` only hands the device on to the handlers: it runs after validation, so it must
 * never be the guard. A body that fails to parse never gets this far; `httpErrors` answers that 401 too. (An `onParse`
 * guard is no option: Elysia honors a route's `parse: "none"` only when it is the first parse hook.) The `"plugin"` scope
 * propagates the hooks to sibling plugins mounted after the guard.
 */
export function deviceAuth(tokens: NamedToken[]) {
  const identified = new WeakMap<Request, string>();

  return new Elysia({ name: "device-auth" })
    .onTransform("plugin", ({ request, status }) => {
      const device = requestDevice(tokens, request);
      if (!device) throw status(401, "Unauthorized");
      identified.set(request, device);
    })
    .derive("plugin", ({ request, status }) => {
      const device = identified.get(request);
      if (!device) throw status(401, "Unauthorized");
      return { device };
    });
}
