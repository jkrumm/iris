import { Elysia } from "elysia";
import { configured } from "../memo/errors.js";
import type { Images } from "../media/images.js";
import type { PinService } from "../pin/service.js";
import type { deviceAuth } from "./auth.js";
import { withInlinedPin } from "./inline-images.js";
import { strictJson } from "./request.js";
import { ErrorBody, Pin, PinKeyParams, PinList, PutPinBody } from "./schemas.js";
import { pinJson, pinListJson } from "./serialize.js";

const PUT_KEYS = ["title", "from", "summary", "tone", "content", "staleAfter"];

/**
 * `/pins/*`: a card any script keeps current under a key. Iris fetches from nobody: the producer pushes the whole card, a repeat
 * of the stored body only moves `checkedAt`. Every token is trusted equally; a pin never sends a push. `GET /pins/:key` carries a
 * document's images as `data:` URLs; a write answers with the references as sent.
 */
export function pinRoutes(deps: {
  pins: PinService | undefined;
  images?: Images | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { auth } = deps;
  const pins = () => configured(deps.pins, "pins");

  return new Elysia({ prefix: "/pins" })
    .use(auth)
    .get("/", { response: { 200: PinList, 503: ErrorBody } }, () => ({
      items: pins().list().map(pinListJson),
    }))
    .get(
      "/:key",
      { params: PinKeyParams, response: { 200: Pin, 404: ErrorBody, 503: ErrorBody } },
      ({ params }) => withInlinedPin(deps.images, pinJson(pins().get(params.key))),
    )
    .put(
      "/:key",
      {
        parse: strictJson(PUT_KEYS),
        params: PinKeyParams,
        body: PutPinBody,
        response: { 200: Pin, 201: Pin, 400: ErrorBody, 409: ErrorBody, 503: ErrorBody },
      },
      ({ params, body, set }) => {
        const { pin, result } = pins().put({ key: params.key, input: body });
        set.status = result === "created" ? 201 : 200;
        return pinJson(pin);
      },
    )
    .delete(
      "/:key",
      { params: PinKeyParams, response: { 404: ErrorBody, 503: ErrorBody } },
      ({ params, set }) => {
        pins().delete(params.key);
        set.status = 204;
      },
    );
}
