import { isDocAttachment, type AskAttachment } from "../ask/ask.js";
import type { Images } from "../media/images.js";
import { isDoc, type PinContent } from "../pin/pin.js";

/**
 * An ask as a reader gets it: the `iris-image:` references of its context and of a document attachment replaced by `data:` URLs.
 * Only reads do this; a write answers with the references as they were sent. Without `images` the ask is returned as it is.
 */
export async function withInlinedAsk<
  T extends { context: string | null; attachment: AskAttachment | null },
>(images: Images | undefined, ask: T): Promise<T> {
  if (!images) return ask;
  const { context, attachment } = ask;
  return {
    ...ask,
    context:
      context === null ? null : (await images.inline({ text: context, format: "markdown" })).text,
    attachment:
      attachment && isDocAttachment(attachment)
        ? {
            ...attachment,
            content: (await images.inline({ text: attachment.content, format: attachment.format }))
              .text,
          }
        : attachment,
  };
}

/** A pin as a reader gets it: the references of a document card replaced by `data:` URLs; a show spec is left alone. */
export async function withInlinedPin<T extends { content: PinContent }>(
  images: Images | undefined,
  pin: T,
): Promise<T> {
  if (!images || !isDoc(pin.content)) return pin;
  const { text } = await images.inline({ text: pin.content.content, format: pin.content.format });
  return { ...pin, content: { ...pin.content, content: text } };
}
