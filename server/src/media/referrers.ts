import { isDocAttachment } from "../ask/ask.js";
import type { AskService } from "../ask/service.js";
import type { MemoStore } from "../memo/store.js";
import { isDoc } from "../pin/pin.js";
import type { PinService } from "../pin/service.js";
import type { AssetStore } from "../ports/assets.js";
import { IMAGE_REF_PREFIX } from "./images.js";

/**
 * The texts of every document that may carry an `iris-image:` reference: the asks' context and document attachments, the pins' documents
 * the documents of the memos' replies and the pictures memos came with. A read that fails rejects, so a sweep never works from a partial list.
 */
export function documentReferrers(deps: {
  store: MemoStore;
  assets: AssetStore;
  asks?: AskService | undefined;
  pins?: PinService | undefined;
}): () => Promise<string[]> {
  const { store, assets, asks, pins } = deps;
  const decoder = new TextDecoder();

  return async () => {
    const texts: string[] = [];
    for (const ask of asks?.list({}) ?? []) {
      const { context, attachment } = ask.request;
      if (context) texts.push(context);
      if (attachment && isDocAttachment(attachment)) texts.push(attachment.content);
    }
    for (const pin of pins?.list() ?? []) {
      if (isDoc(pin.request.content)) texts.push(pin.request.content.content);
    }
    for (const id of store.listImageIds()) texts.push(`${IMAGE_REF_PREFIX}${id}`);
    for (const memoId of await assets.listMemos()) {
      for (const artifact of store.getMemo(memoId)?.replyArtifacts ?? []) {
        if (artifact.kind !== "doc") continue;
        const bytes = await assets.read({ memoId, assetId: artifact.id });
        if (bytes) texts.push(decoder.decode(bytes));
      }
    }
    return texts;
  };
}
