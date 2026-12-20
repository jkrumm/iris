import type { AssetStore } from "../ports/assets.js";
import type { DiagramRenderer } from "../ports/diagram.js";
import type { FactoryArtifacts } from "../ports/factory-artifacts.js";
import { log } from "../telemetry/log.js";
import { extractFences } from "./fences.js";
import { createKeyedQueue } from "./keyed-queue.js";
import type { ReplyArtifact, ReplyAsset } from "./memo.js";
import { MAX_FACTORY_DOC_BYTES, extractReplyArtifacts } from "./reply-artifacts.js";
import { viewToShow } from "./view-to-show.js";
import type { MemoStore, StagedReplyAssets } from "./store.js";

export { extractFences } from "./fences.js";

/** More Mermaid fences than this in one reply: the rest stay code blocks (a bound on the work one reply can cause). */
export const MAX_BLOCKS = 12;

/** The source of every top-level ```mermaid fence, in document order. */
export function extractMermaidBlocks(markdown: string): string[] {
  return extractFences(markdown)
    .filter((fence) => fence.lang === "mermaid")
    .map((fence) => fence.source);
}

/** Rows examined per boot sweep: a bound on the render work one start-up can cause. */
const BACKFILL_LIMIT = 50;

/** Memo directories examined per boot sweep: a bound on the file-system work one start-up can cause. */
const SWEEP_LIMIT = 200;

export interface ReplyAssets {
  /**
   * Renders every Mermaid block of `replyText` and stores the valid `iris-show` / `iris-doc` artifacts (as files under
   * fresh ids), then stages them all with the store: no row, so nothing on the wire, until `MemoStore.completeStep` commits
   * this reply. A commit that wins replaces the rows of the earlier reply and prunes its files; one that loses its
   * compare-and-set leaves the earlier reply's rows and files alone and removes only these new files
   * (`reply.assets_discarded`). Never throws: a block that cannot be rendered (`reply.render_failed`) or stored, or an
   * artifact that cannot be stored (`reply.store_failed`), stays a code block, a reply whose Mermaid blocks all fail
   * commits with the failed marker (the backfill skips it; artifacts never set it), and a failure of the whole pass
   * (`reply.assets_failed`, its new files removed) leaves the reply as plain markdown.
   */
  sync(params: { memoId: string; replyText: string }): Promise<void>;
  /**
   * The files of a reply whose memo row does not exist yet (a post): the caller writes the rows of the returned attempt with
   * the memo and then calls its `onSettled`. Never throws.
   */
  prepare(params: { memoId: string; replyText: string }): Promise<StagedReplyAssets>;
  /**
   * Renders the assets of older, committed replies that contain a Mermaid fence and have none: Mermaid only, artifacts
   * are never backfilled (a reply from before them keeps its fences as code blocks). At most `limit` memos,
   * newest first, each serialized with the memo's other passes. Idempotent: a memo that has assets, or whose blocks all
   * failed to render (marked until its reply changes), is not a candidate. Never throws. Resolves with how many memos got assets.
   */
  backfill(params?: { limit?: number }): Promise<number>;
  /**
   * Removes the files under the asset directory that no `reply_assets` or `reply_artifacts` row names and no in-flight attempt has staged: what a
   * crash between a commit and its prune left behind, and files of a memo that no longer exists. At most `limit` memo
   * directories, most recently changed first, each inside the memo's queue (never between a render's write and its staging).
   * A file a row references is never touched. Logs what it removed (`reply.orphans_removed`). Never throws. Resolves with the
   * number of files removed.
   */
  sweep(params?: { limit?: number }): Promise<number>;
  /** Ends a running or future `backfill` or `sweep` after the memo it is on; `sync` is unaffected. Call before `idle()` at shutdown. */
  stop(): void;
  /** Resolves when the passes and discards that are running or queued have finished (shutdown drain). */
  idle(): Promise<void>;
}

export function createReplyAssets(deps: {
  store: MemoStore;
  assets: AssetStore;
  renderer: DiagramRenderer;
  /** Resolves `iris-doc artifact=<id>` fences; without it such a fence stays a code block. */
  factory?: FactoryArtifacts;
  /** Called synchronously when a reply this module staged is committed (the commit that moves the memo past `act`); it must not throw. */
  onCommitted?: (params: { memoId: string; replyText: string }) => void;
}): ReplyAssets {
  const { store, assets, renderer, factory, onCommitted } = deps;
  // Passes for one memo run one after another: a later pass's prune must not delete the files an earlier one just stored.
  const perMemo = createKeyedQueue();
  const running = new Set<Promise<unknown>>();
  // Files an attempt has staged and the store has not settled yet: no row names them, they are not orphans.
  const holds = new Map<string, ReadonlySet<string>>();
  let stopped = false;
  const track = <T>(task: Promise<T>) => {
    running.add(task);
    const forget = () => running.delete(task);
    task.then(forget, forget);
    return task;
  };

  async function renderBlock(params: { memoId: string; block: number; source: string }) {
    const { memoId, block, source } = params;
    let rendered;
    try {
      rendered = await renderer.render(source);
    } catch (err) {
      log("reply.render_failed", { memo_id: memoId, block, error: String(err) });
      return { assets: [], rejected: true };
    }
    const { width, height } = rendered;
    const files: { asset: ReplyAsset; bytes: Uint8Array }[] = [];
    for (const scheme of ["light", "dark"] as const) {
      const { svg, png } = rendered[scheme];
      const common = { block, scheme, width, height };
      files.push(
        {
          asset: { id: crypto.randomUUID(), format: "svg", ...common },
          bytes: new TextEncoder().encode(svg),
        },
        { asset: { id: crypto.randomUUID(), format: "png", ...common }, bytes: png },
      );
    }
    try {
      for (const { asset, bytes } of files) {
        await assets.put({ memoId, assetId: asset.id, bytes });
      }
    } catch (err) {
      log("reply.store_failed", { memo_id: memoId, block, error: String(err) });
      await assets
        .remove({ memoId, assetIds: files.map((f) => f.asset.id) })
        .catch(() => undefined);
      return { assets: [], rejected: false };
    }
    return { assets: files.map((f) => f.asset), rejected: false };
  }

  /**
   * Renders and stores every block of the reply (capped); the files exist, nothing references them yet. `blocks` is how many
   * were tried, `rejected` how many the renderer refused (a block that failed to store is not one: that may pass next time).
   */
  async function renderReply(memoId: string, replyText: string) {
    const stored: ReplyAsset[] = [];
    let rejected = 0;
    const sources = extractMermaidBlocks(replyText);
    if (sources.length > MAX_BLOCKS) {
      log("reply.blocks_capped", { memo_id: memoId, total: sources.length, cap: MAX_BLOCKS });
    }
    for (const [block, source] of sources.slice(0, MAX_BLOCKS).entries()) {
      // Rendering is synchronous CPU work: let queued requests run between two blocks.
      await new Promise((resolve) => setImmediate(resolve));
      const result = await renderBlock({ memoId, block, source });
      stored.push(...result.assets);
      if (result.rejected) rejected++;
    }
    return { stored, blocks: Math.min(sources.length, MAX_BLOCKS), rejected };
  }

  /**
   * The content of an `artifact=<id>` fence: the factory's document as is, a view as a board of its figures (as of now), or,
   * over the cap, a view that cannot be mapped or when the factory cannot be read, a markdown stub with the Console link, so the owner always has the way to the page. Null: no factory is wired.
   * Never throws.
   */
  async function resolveRef(params: { memoId: string; index: number; ref: string }) {
    const { memoId, index, ref } = params;
    if (!factory) {
      log("reply.artifact_invalid", { memo_id: memoId, kind: "doc", index, reason: "unavailable" });
      return null;
    }
    const stub = (docTitle: string | null, note: string) => {
      const heading = docTitle === null ? "" : `# ${docTitle}\n\n`;
      const text = `${heading}${note}\n\n[Open in the Console](${factory.consoleUrl(ref)})\n`;
      return {
        title: docTitle,
        format: "markdown" as const,
        bytes: new TextEncoder().encode(text),
        kind: "doc" as const,
      };
    };
    const cleanTitle = (raw: string) => raw.replace(/\s+/g, " ").trim().slice(0, 200) || null;
    const tooLarge = (docTitle: string, size: number) =>
      stub(
        cleanTitle(docTitle),
        `This document is ${Math.ceil(size / 1024)} KB, too large to show here.`,
      );
    let found;
    try {
      found = await factory.read(ref, { maxBytes: MAX_FACTORY_DOC_BYTES });
    } catch (err) {
      log("reply.artifact_fetch_failed", { memo_id: memoId, ref, reason: String(err) });
      return stub(null, "This document could not be loaded.");
    }
    if (found === null) {
      log("reply.artifact_fetch_failed", { memo_id: memoId, ref, reason: "unavailable" });
      return stub(null, "This document could not be loaded.");
    }
    if ("tooLarge" in found) return tooLarge(found.title, found.bytes);
    if ("view" in found) {
      const shown = viewToShow(found.view, factory.consoleUrl(ref));
      if (shown.ok) {
        return {
          title: cleanTitle(found.view.title) ?? cleanTitle(found.title),
          format: null,
          bytes: shown.bytes,
          kind: "show" as const,
        };
      }
      log("reply.artifact_fetch_failed", { memo_id: memoId, ref, reason: shown.reason });
      return stub(cleanTitle(found.view.title), "This view could not be shown here.");
    }
    // A port that ignores `maxBytes` must not put a larger file under the asset directory.
    if (found.bytes.byteLength > MAX_FACTORY_DOC_BYTES) {
      return tooLarge(found.title, found.bytes.byteLength);
    }
    return {
      title: cleanTitle(found.title),
      format: found.format,
      bytes: found.bytes,
      kind: "doc" as const,
    };
  }

  /**
   * Stores the reply's valid artifacts under fresh ids, a factory reference as the document it names (or its stub); one that
   * cannot be stored (`reply.store_failed`) is dropped alone.
   */
  async function storeArtifacts(memoId: string, replyText: string) {
    const stored: ReplyArtifact[] = [];
    for (const extracted of extractReplyArtifacts({ memoId, replyText })) {
      const artifact =
        extracted.ref === undefined
          ? extracted
          : await resolveRef({ memoId, index: extracted.index, ref: extracted.ref }).then(
              (doc) => doc && { ...doc, index: extracted.index },
            );
      if (!artifact) continue;
      const id = crypto.randomUUID();
      try {
        await assets.put({ memoId, assetId: id, bytes: artifact.bytes });
      } catch (err) {
        log("reply.store_failed", {
          memo_id: memoId,
          kind: artifact.kind,
          index: artifact.index,
          error: String(err),
        });
        await assets.remove({ memoId, assetIds: [id] }).catch(() => undefined);
        continue;
      }
      stored.push({
        id,
        index: artifact.index,
        kind: artifact.kind,
        title: artifact.title,
        format: artifact.format,
        bytes: artifact.bytes.byteLength,
      });
    }
    return stored;
  }

  /** The files a memo's rows name: Mermaid renderings and artifacts. */
  function rowFiles(memoId: string): string[] {
    const memo = store.getMemo(memoId);
    return [
      ...(memo?.replyBlocks ?? []).flatMap((b) => [
        b.svg.light,
        b.svg.dark,
        b.png.light,
        b.png.dark,
      ]),
      ...(memo?.replyArtifacts ?? []).map((a) => a.id),
    ];
  }

  /** Deletes every file of the memo that no row names. */
  async function pruneToRows(memoId: string) {
    await assets.prune({ memoId, keep: new Set(rowFiles(memoId)) });
  }

  /** Drops a hold, unless a newer staging of the memo has replaced it already. */
  const release = (memoId: string, held: ReadonlySet<string>) => {
    if (holds.get(memoId) === held) holds.delete(memoId);
  };

  /** What follows the store settling a staged reply, inside the memo's queue. */
  function settled(params: {
    memoId: string;
    stored: readonly string[];
    failed: boolean;
    held: ReadonlySet<string>;
    replyText: string;
  }) {
    const { memoId, stored, failed, held, replyText } = params;
    return (outcome: "committed" | "discarded") => {
      release(memoId, held);
      if (outcome === "committed") onCommitted?.({ memoId, replyText });
      if (outcome === "discarded") log("reply.assets_discarded", { memo_id: memoId });
      if (outcome === "committed" && failed) log("reply.assets_marked_failed", { memo_id: memoId });
      // Committed: the earlier reply's files are unreferenced now. Discarded: only this attempt's files go.
      const cleanup =
        outcome === "committed"
          ? () => pruneToRows(memoId)
          : () => assets.remove({ memoId, assetIds: [...stored] });
      void track(perMemo(memoId, cleanup)).catch((err: unknown) =>
        log("reply.assets_failed", { memo_id: memoId, error: String(err) }),
      );
    };
  }

  /**
   * Renders and stores a reply's files, held against the boot sweep until the returned attempt is settled: by the store
   * (`stageReplyAssets`) or by a caller that writes the rows itself. Never throws; on a failure nothing is left behind.
   */
  async function attempt(memoId: string, replyText: string): Promise<StagedReplyAssets> {
    let stored: ReplyAsset[] = [];
    let artifacts: ReplyArtifact[] = [];
    try {
      const rendered = await renderReply(memoId, replyText);
      stored = rendered.stored;
      artifacts = await storeArtifacts(memoId, replyText);
      // Marked only when the renderer refused every block: a failed store (a full disk) is worth another try at boot.
      const failed = rendered.blocks > 0 && rendered.rejected === rendered.blocks;
      // Held for as long as the files have no row: the boot sweep must not take them for orphans.
      const files = [...stored.map((a) => a.id), ...artifacts.map((a) => a.id)];
      const held = new Set(files);
      holds.set(memoId, held);
      return {
        replyText,
        assets: stored,
        artifacts,
        failed,
        onSettled: settled({ memoId, stored: files, failed, held, replyText }),
      };
    } catch (err) {
      log("reply.assets_failed", { memo_id: memoId, error: String(err) });
      const files = [...stored.map((a) => a.id), ...artifacts.map((a) => a.id)];
      await assets.remove({ memoId, assetIds: files }).catch(() => undefined);
      return { replyText, assets: [], artifacts: [], failed: false, onSettled: () => undefined };
    }
  }

  async function run(memoId: string, replyText: string) {
    const staged = await attempt(memoId, replyText);
    let taken = false;
    try {
      // False for a memo purged while it rendered: no row is left to own the files. Once taken, the store settles them.
      taken = store.stageReplyAssets(memoId, staged);
    } catch (err) {
      log("reply.assets_failed", { memo_id: memoId, error: String(err) });
    }
    if (taken) return;
    holds.delete(memoId);
    const files = [...staged.assets.map((a) => a.id), ...staged.artifacts.map((a) => a.id)];
    await assets.remove({ memoId, assetIds: files }).catch(() => undefined);
  }

  /** One memo of the backfill, inside its queue: the reply is read again, a retry or deletion in between wins. */
  async function backfillOne(memoId: string, replyText: string) {
    const stored: ReplyAsset[] = [];
    let attached = false;
    try {
      const memo = store.getMemo(memoId);
      if (!memo || memo.deletedAt !== null || memo.replyText !== replyText) return false;
      if (memo.replyBlocks.length > 0) return false;
      const rendered = await renderReply(memoId, replyText);
      stored.push(...rendered.stored);
      if (stored.length === 0) {
        // The renderer refused every diagram: remember it, or the next boot renders them all again.
        if (
          rendered.rejected === rendered.blocks &&
          store.markReplyAssetsFailed({ id: memoId, replyText })
        ) {
          log("reply.assets_marked_failed", { memo_id: memoId });
        }
        return false;
      }
      attached = store.attachReplyAssets({ id: memoId, replyText, assets: stored });
      return attached;
    } catch (err) {
      log("reply.assets_failed", { memo_id: memoId, error: String(err) });
      return false;
    } finally {
      if (!attached) {
        await assets.remove({ memoId, assetIds: stored.map((a) => a.id) }).catch(() => undefined);
      }
    }
  }

  /** One memo directory of the sweep, inside its queue: rows and holds are read after the queue reached it. */
  async function sweepOne(memoId: string) {
    const keep = new Set([...rowFiles(memoId), ...(holds.get(memoId) ?? [])]);
    const orphans = (await assets.list(memoId)).filter((name) => !keep.has(name));
    if (orphans.length === 0) return 0;
    await assets.prune({ memoId, keep });
    log("reply.orphans_removed", { memo_id: memoId, count: orphans.length, files: orphans });
    return orphans.length;
  }

  async function sweep(limit: number) {
    let examined = 0;
    let removed = 0;
    // Null until the listing is known: a failed listing leaves nothing to compare `examined` with.
    let total: number | null = null;
    try {
      const memoIds = await assets.listMemos();
      total = memoIds.length;
      for (const memoId of memoIds) {
        if (examined >= limit || stopped) break;
        examined++;
        try {
          removed += await perMemo(memoId, () => sweepOne(memoId));
        } catch (err) {
          log("reply.sweep_failed", { memo_id: memoId, error: String(err) });
        }
      }
    } catch (err) {
      log("reply.sweep_failed", { error: String(err) });
    }
    // `skipped` directories were left for a later boot (or a stop): the limit is visible when it bites; null when the listing failed.
    log("reply.sweep", { examined, removed, skipped: total === null ? null : total - examined });
    return removed;
  }

  async function backfill(limit: number) {
    let done = 0;
    let examined = 0;
    let beforeSeq: number | undefined;
    try {
      // `stopped` is set by stop() while a page is being worked on
      // oxlint-disable-next-line eslint/no-unmodified-loop-condition
      while (examined < limit && !stopped) {
        const page = store.listReplyAssetCandidates({ beforeSeq, limit: 100 });
        if (page.length === 0) break;
        for (const candidate of page) {
          beforeSeq = candidate.seq;
          // The query matches the word; only a real top-level fence is work (and counts against the bound).
          if (extractMermaidBlocks(candidate.replyText).length === 0) continue;
          if (examined >= limit || stopped) break;
          examined++;
          if (await perMemo(candidate.id, () => backfillOne(candidate.id, candidate.replyText))) {
            done++;
          }
        }
        if (page.length < 100) break;
      }
    } catch (err) {
      log("reply.backfill_failed", { error: String(err) });
    }
    log("reply.backfill", { examined, rendered: done });
    return done;
  }

  return {
    sync: ({ memoId, replyText }) => track(perMemo(memoId, () => run(memoId, replyText))),
    prepare: ({ memoId, replyText }) => track(perMemo(memoId, () => attempt(memoId, replyText))),
    stop: () => {
      stopped = true;
    },
    backfill: ({ limit = BACKFILL_LIMIT } = {}) => track(backfill(limit)),
    sweep: ({ limit = SWEEP_LIMIT } = {}) => track(sweep(limit)),
    idle: async () => {
      while (running.size > 0) await Promise.allSettled(running);
    },
  };
}
