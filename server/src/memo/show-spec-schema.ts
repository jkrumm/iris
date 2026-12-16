import { z } from "zod";
import { ShowSpec } from "./reply-artifacts.js";

type Node = Record<string, unknown>;

const isNode = (value: unknown): value is Node =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** `type: [a, b]` as `anyOf` of single types: the strict Ajv the contract check compiles with rejects the type-array form. */
export function expandTypeUnions(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(expandTypeUnions);
  if (!isNode(value)) return value;
  const out: Node = {};
  for (const [key, child] of Object.entries(value)) {
    if (key === "type" && Array.isArray(child)) {
      out["anyOf"] = child.map((type) => ({ type }));
    } else out[key] = expandTypeUnions(child);
  }
  return out;
}

/** `ShowSpec` as plain JSON Schema without `$schema`: the `artifacts.show-spec` contract, and what an ask's attachment embeds. */
export function showSpecJsonSchema(): Node {
  const { $schema: _ignored, ...rest } = expandTypeUnions(
    z.toJSONSchema(ShowSpec, { target: "draft-2020-12", io: "input" }),
  ) as Node;
  return rest;
}
