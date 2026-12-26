import { expect, it } from "bun:test";
import * as schemas from "./schemas.js";

it("every wire schema serializes to a plain JSON Schema with a type", () => {
  for (const schema of Object.values(schemas)) {
    expect(JSON.parse(JSON.stringify(schema))).toMatchObject({ type: expect.any(String) });
  }
});
