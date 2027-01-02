/** The summary headline inside `summary_json` of the memo row aliased `row` (a malformed value indexes as no headline). */
export const summaryHeadline = (row: string) =>
  `CASE WHEN json_valid(${row}.summary_json) THEN json_extract(${row}.summary_json, '$.headline') END`;

/** The five indexed texts of migration 19, in the column order of `memo_fts`, for the memo row aliased `row` and a thread title expression. */
const searchValues = (row: string, threadTitle: string) =>
  `${row}.transcript, ${summaryHeadline(row)}, ${row}.reply_text, ${row}.hermes_headline, ${threadTitle}`;
const SEARCH_COLUMNS = "transcript, headline, reply, hermes_headline, thread_title";
const titleOf = (row: string) => `(SELECT t.title FROM threads t WHERE t.id = ${row}.thread_id)`;

/** Append-only: a shipped migration is never edited, a schema change is a new entry at the end. */
export const MIGRATIONS: readonly string[] = [
  `
  CREATE TABLE memos (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    id TEXT NOT NULL UNIQUE,
    mode TEXT NOT NULL,
    device TEXT NOT NULL,
    started_at TEXT NOT NULL,
    state TEXT NOT NULL,
    failed_step TEXT,
    error TEXT,
    segment_count INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  );
  CREATE INDEX memos_state ON memos (state);

  CREATE TABLE segments (
    memo_id TEXT NOT NULL REFERENCES memos (id) ON DELETE CASCADE,
    idx INTEGER NOT NULL,
    bytes INTEGER NOT NULL,
    PRIMARY KEY (memo_id, idx)
  );

  CREATE TABLE memo_steps (
    memo_id TEXT NOT NULL REFERENCES memos (id) ON DELETE CASCADE,
    step TEXT NOT NULL,
    status TEXT NOT NULL,
    started_at TEXT NOT NULL,
    finished_at TEXT,
    error TEXT,
    usage_json TEXT,
    cost_usd REAL,
    PRIMARY KEY (memo_id, step)
  );
  `,
  // Segments become idempotent by content. Rows from before this migration keep an empty sha256.
  `
  ALTER TABLE segments ADD COLUMN sha256 TEXT NOT NULL DEFAULT '';
  ALTER TABLE segments ADD COLUMN received_at TEXT NOT NULL DEFAULT '';
  `,
  // Step results live on the memo itself: one row answers "what came out of this memo".
  `
  ALTER TABLE memos ADD COLUMN audio_seconds REAL;
  ALTER TABLE memos ADD COLUMN transcript TEXT;
  ALTER TABLE memos ADD COLUMN route TEXT;
  ALTER TABLE memos ADD COLUMN destination_ref TEXT;
  ALTER TABLE memos ADD COLUMN reply_text TEXT;
  ALTER TABLE memos ADD COLUMN summary_json TEXT;
  `,
  // Registered clients (keyed by the authenticated device name) and per-memo Live Activity tokens.
  `
  CREATE TABLE devices (
    device TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    platform TEXT NOT NULL,
    apns_token TEXT,
    apns_env TEXT,
    push_to_start_token TEXT,
    last_seen_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  );

  CREATE TABLE activity_tokens (
    memo_id TEXT PRIMARY KEY REFERENCES memos (id) ON DELETE CASCADE,
    token TEXT NOT NULL,
    updated_at TEXT NOT NULL
  );
  `,
  // The routing decision log: one row per route outcome (and, later, per answer or correction).
  `
  CREATE TABLE route_decisions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    memo_id TEXT NOT NULL REFERENCES memos (id) ON DELETE CASCADE,
    created_at TEXT NOT NULL,
    source TEXT NOT NULL CHECK (source IN ('mode', 'prefix', 'decide', 'default', 'answer', 'correction')),
    destination TEXT,
    tab TEXT,
    confidence REAL,
    model TEXT,
    cost_usd REAL,
    reason TEXT,
    outcome TEXT NOT NULL CHECK (outcome IN ('routed', 'needs_route'))
  );
  CREATE INDEX route_decisions_memo ON route_decisions (memo_id, id);
  `,
  // Threads: a Hermes session that one or more memos ran in. `id` is the Hermes session id.
  `
  CREATE TABLE threads (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL CHECK (kind IN ('chat', 'hermes')),
    title TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    last_memo_id TEXT
  );
  ALTER TABLE memos ADD COLUMN thread_id TEXT;
  CREATE INDEX memos_thread ON memos (thread_id);

  -- Existing hermes memos each ran in their own session (the memo id): one thread per distinct destination_ref,
  -- titled from the first memo's transcript like the adapter does (newlines and tabs flattened; runs of spaces are kept).
  WITH first_memo AS (
    SELECT f.destination_ref AS ref, f.created_at AS created_at,
      trim(replace(replace(replace(COALESCE(f.transcript, ''), char(10), ' '), char(13), ' '), char(9), ' ')) AS text
    FROM memos f
    WHERE f.route = 'hermes' AND f.destination_ref IS NOT NULL
      AND f.seq = (SELECT MIN(x.seq) FROM memos x WHERE x.route = 'hermes' AND x.destination_ref = f.destination_ref)
  )
  INSERT INTO threads (id, kind, title, created_at, updated_at, last_memo_id)
  SELECT ref, 'hermes',
    CASE WHEN length(text) > 60 THEN rtrim(substr(text, 1, 59)) || '…' ELSE text END,
    created_at,
    (SELECT MAX(x.updated_at) FROM memos x WHERE x.route = 'hermes' AND x.destination_ref = first_memo.ref),
    (SELECT x.id FROM memos x WHERE x.route = 'hermes' AND x.destination_ref = first_memo.ref
       ORDER BY x.updated_at DESC, x.seq DESC LIMIT 1)
  FROM first_memo;
  UPDATE memos SET thread_id = destination_ref WHERE route = 'hermes' AND destination_ref IS NOT NULL;
  `,
  // History search: an external-content FTS5 index over the transcript and the summary headline. The content is a
  // view because the headline lives inside `summary_json` (a malformed value indexes as no headline instead of
  // failing the write), which also lets `rebuild` and `integrity-check` read it. Triggers keep the index in step
  // with `memos`; the last statement backfills the memos that exist already.
  `
  CREATE VIEW memo_search AS
    SELECT seq, transcript, CASE WHEN json_valid(summary_json) THEN json_extract(summary_json, '$.headline') END AS headline FROM memos;

  CREATE VIRTUAL TABLE memo_fts USING fts5(
    transcript, headline,
    content = 'memo_search', content_rowid = 'seq',
    tokenize = 'unicode61 remove_diacritics 2'
  );

  CREATE TRIGGER memo_fts_insert AFTER INSERT ON memos BEGIN
    INSERT INTO memo_fts (rowid, transcript, headline)
    VALUES (new.seq, new.transcript, CASE WHEN json_valid(new.summary_json) THEN json_extract(new.summary_json, '$.headline') END);
  END;
  CREATE TRIGGER memo_fts_delete AFTER DELETE ON memos BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, transcript, headline)
    VALUES ('delete', old.seq, old.transcript, CASE WHEN json_valid(old.summary_json) THEN json_extract(old.summary_json, '$.headline') END);
  END;
  CREATE TRIGGER memo_fts_update AFTER UPDATE OF transcript, summary_json ON memos BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, transcript, headline)
    VALUES ('delete', old.seq, old.transcript, CASE WHEN json_valid(old.summary_json) THEN json_extract(old.summary_json, '$.headline') END);
    INSERT INTO memo_fts (rowid, transcript, headline)
    VALUES (new.seq, new.transcript, CASE WHEN json_valid(new.summary_json) THEN json_extract(new.summary_json, '$.headline') END);
  END;

  INSERT INTO memo_fts (memo_fts) VALUES ('rebuild');
  `,
  // Memo flags (swipe actions): done, favorite, archive and soft delete. Times are ISO text like the other time columns.
  `
  ALTER TABLE memos ADD COLUMN done INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE memos ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE memos ADD COLUMN archived_at TEXT;
  ALTER TABLE memos ADD COLUMN deleted_at TEXT;
  CREATE INDEX memos_deleted_at ON memos (deleted_at) WHERE deleted_at IS NOT NULL;
  `,
  // Automatic retries of transient step failures: how many tries the step has used (a manual retry deletes the row).
  `
  ALTER TABLE memo_steps ADD COLUMN attempts INTEGER NOT NULL DEFAULT 1;
  `,
  // The stats reads filter on `memos.created_at >= ?` and `memo_steps.started_at >= ?`.
  `
  CREATE INDEX memos_created_at ON memos (created_at);
  CREATE INDEX memo_steps_started_at ON memo_steps (started_at);
  `,
  // Rendered Mermaid blocks of a reply (docs/TDD.md §3): one row per file, the bytes live under <data>/assets/<memo_id>/<id>.
  `
  CREATE TABLE reply_assets (
    memo_id TEXT NOT NULL REFERENCES memos (id) ON DELETE CASCADE,
    id TEXT NOT NULL,
    block_index INTEGER NOT NULL,
    format TEXT NOT NULL CHECK (format IN ('svg', 'png')),
    scheme TEXT NOT NULL CHECK (scheme IN ('light', 'dark')),
    width INTEGER NOT NULL,
    height INTEGER NOT NULL,
    PRIMARY KEY (memo_id, id)
  );
  `,
  // How many leading transcript words a spoken routing prefix covers (a tab name can have several); NULL on older rows.
  `
  ALTER TABLE route_decisions ADD COLUMN prefix_words INTEGER;
  `,
  // Set when a committed reply has Mermaid fences and not one rendered, so the boot backfill does not try it again; a changed reply clears it.
  `
  ALTER TABLE memos ADD COLUMN reply_assets_failed INTEGER NOT NULL DEFAULT 0;
  `,
  // Hermes decides (docs/TDD.md §3 "Hermes decides"): the memo keeps what Hermes called it (`kind`), the headline of its iris block
  // (`hermes_headline`, notify's fallback when summarize has no result) and the tool names of the turn (`actions_json`, a JSON
  // array). Memos parked at `needs_route` become `failed(act)`, so Retry from Act delivers them; a memo that was mid-pipeline in
  // `routed` (a state the new pipeline has no step for) moves back to `transcribed`. `summarize` stays a step, so `summarized`
  // memos are untouched. `route_decisions` stays as history and is never written again.
  `
  ALTER TABLE memos ADD COLUMN kind TEXT;
  ALTER TABLE memos ADD COLUMN hermes_headline TEXT;
  ALTER TABLE memos ADD COLUMN actions_json TEXT;
  CREATE INDEX memos_kind ON memos (kind) WHERE kind IS NOT NULL;

  INSERT OR REPLACE INTO memo_steps (memo_id, step, status, started_at, finished_at, error, attempts)
  SELECT id, 'act', 'failed', updated_at, updated_at, 'parked before routing moved to Hermes', 1
  FROM memos WHERE state = 'needs_route' AND done = 0 AND deleted_at IS NULL;
  UPDATE memos SET state = 'failed', failed_step = 'act', error = 'parked before routing moved to Hermes'
  WHERE state = 'needs_route' AND done = 0 AND deleted_at IS NULL;

  UPDATE memos SET state = 'transcribed' WHERE state = 'routed';
  `,
  // Asks of the software factory already announced by push: a restart or a replayed change stream never sends one twice.
  // The `*baseline*` row marks the first-ever scan (finished when its `pushed_at` is set); `pushed_at` NULL = seen, not announced yet.
  `
  CREATE TABLE factory_ask_pushes (
    ask_id TEXT PRIMARY KEY,
    first_seen_at TEXT NOT NULL,
    pushed_at TEXT
  );
  `,
  // Iris is a Hermes client only (Issue 403): the factory push ledger of entry 15 is gone with the feature.
  `
  DROP TABLE IF EXISTS factory_ask_pushes;
  `,
  // Typed artifacts of a reply (docs/TDD.md §3): one row per `iris-show` spec or `iris-doc` document, the bytes live under <data>/assets/<memo_id>/<id>.
  `
  CREATE TABLE reply_artifacts (
    memo_id TEXT NOT NULL REFERENCES memos (id) ON DELETE CASCADE,
    id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('show', 'doc')),
    artifact_index INTEGER NOT NULL,
    title TEXT,
    format TEXT CHECK (format IN ('markdown', 'html')),
    bytes INTEGER NOT NULL,
    PRIMARY KEY (memo_id, id)
  );
  `,
  // A short gist of what the speaker said, written by `summarize` for a transcript over 400 characters; NULL otherwise.
  `
  ALTER TABLE memos ADD COLUMN transcript_gist TEXT;
  `,
  // Search covers what Hermes answered and the conversation too: the index is rebuilt over the transcript, the summary headline,
  // the reply text, `hermes_headline` and the thread title (a view joins the title). `memo_fts_vocab` (fts5vocab) lists the indexed
  // terms, which typo correction reads when an exact query finds nothing. A thread insert or title update reindexes its memos.
  `
  DROP TRIGGER memo_fts_insert;
  DROP TRIGGER memo_fts_delete;
  DROP TRIGGER memo_fts_update;
  DROP TABLE memo_fts;
  DROP VIEW memo_search;

  CREATE VIEW memo_search AS
    SELECT memos.seq AS seq, memos.transcript AS transcript, ${summaryHeadline("memos")} AS headline,
      memos.reply_text AS reply, memos.hermes_headline AS hermes_headline, ${titleOf("memos")} AS thread_title
    FROM memos;

  CREATE VIRTUAL TABLE memo_fts USING fts5(
    ${SEARCH_COLUMNS},
    content = 'memo_search', content_rowid = 'seq',
    tokenize = 'unicode61 remove_diacritics 2'
  );
  CREATE VIRTUAL TABLE memo_fts_vocab USING fts5vocab (memo_fts, row);

  CREATE TRIGGER memo_fts_insert AFTER INSERT ON memos BEGIN
    INSERT INTO memo_fts (rowid, ${SEARCH_COLUMNS})
    VALUES (new.seq, ${searchValues("new", titleOf("new"))});
  END;
  CREATE TRIGGER memo_fts_delete AFTER DELETE ON memos BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, ${SEARCH_COLUMNS})
    VALUES ('delete', old.seq, ${searchValues("old", titleOf("old"))});
  END;
  CREATE TRIGGER memo_fts_update AFTER UPDATE OF transcript, summary_json, reply_text, hermes_headline, thread_id ON memos BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, ${SEARCH_COLUMNS})
    VALUES ('delete', old.seq, ${searchValues("old", titleOf("old"))});
    INSERT INTO memo_fts (rowid, ${SEARCH_COLUMNS})
    VALUES (new.seq, ${searchValues("new", titleOf("new"))});
  END;
  CREATE TRIGGER memo_fts_thread_insert AFTER INSERT ON threads BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, ${SEARCH_COLUMNS})
    SELECT 'delete', m.seq, ${searchValues("m", "NULL")} FROM memos m WHERE m.thread_id = new.id;
    INSERT INTO memo_fts (rowid, ${SEARCH_COLUMNS})
    SELECT m.seq, ${searchValues("m", "new.title")} FROM memos m WHERE m.thread_id = new.id;
  END;
  CREATE TRIGGER memo_fts_thread_update AFTER UPDATE OF title ON threads BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, ${SEARCH_COLUMNS})
    SELECT 'delete', m.seq, ${searchValues("m", "old.title")} FROM memos m WHERE m.thread_id = new.id;
    INSERT INTO memo_fts (rowid, ${SEARCH_COLUMNS})
    SELECT m.seq, ${searchValues("m", "new.title")} FROM memos m WHERE m.thread_id = new.id;
  END;

  INSERT INTO memo_fts (memo_fts) VALUES ('rebuild');
  `,
  // A transcript continued with further recordings is a thread of kind `transcript` (its id is the first memo's id). SQLite cannot alter
  // a CHECK, so the table is rebuilt; dropping it takes the two search triggers on `threads` with it, so they are created again below
  // exactly as entry 19 made them.
  `
  CREATE TABLE threads_new (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL CHECK (kind IN ('chat', 'hermes', 'transcript')),
    title TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    last_memo_id TEXT
  );
  INSERT INTO threads_new (id, kind, title, created_at, updated_at, last_memo_id)
    SELECT id, kind, title, created_at, updated_at, last_memo_id FROM threads;
  DROP TABLE threads;
  PRAGMA legacy_alter_table = ON;
  ALTER TABLE threads_new RENAME TO threads;
  PRAGMA legacy_alter_table = OFF;

  CREATE TRIGGER memo_fts_thread_insert AFTER INSERT ON threads BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, ${SEARCH_COLUMNS})
    SELECT 'delete', m.seq, ${searchValues("m", "NULL")} FROM memos m WHERE m.thread_id = new.id;
    INSERT INTO memo_fts (rowid, ${SEARCH_COLUMNS})
    SELECT m.seq, ${searchValues("m", "new.title")} FROM memos m WHERE m.thread_id = new.id;
  END;
  CREATE TRIGGER memo_fts_thread_update AFTER UPDATE OF title ON threads BEGIN
    INSERT INTO memo_fts (memo_fts, rowid, ${SEARCH_COLUMNS})
    SELECT 'delete', m.seq, ${searchValues("m", "old.title")} FROM memos m WHERE m.thread_id = new.id;
    INSERT INTO memo_fts (rowid, ${SEARCH_COLUMNS})
    SELECT m.seq, ${searchValues("m", "new.title")} FROM memos m WHERE m.thread_id = new.id;
  END;
  `,
  // Asks (`src/ask/`): a question an agent puts to the owner. The request is one JSON column (it never changes); `due_at` is the
  // earlier of its fallback and expiry time, when an open ask lapses. `(caller, key)` makes a create idempotent per token.
  `
  CREATE TABLE asks (
    id TEXT PRIMARY KEY,
    caller TEXT NOT NULL,
    key TEXT NOT NULL,
    request_json TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN ('open', 'answered', 'lapsed', 'withdrawn')),
    due_at TEXT,
    created_at TEXT NOT NULL,
    closed_at TEXT,
    answer_json TEXT,
    outcome_json TEXT,
    UNIQUE (caller, key)
  );
  CREATE INDEX asks_state_due ON asks (state, due_at);
  CREATE INDEX asks_closed_at ON asks (closed_at);
  `,
  // Pins (`src/pin/`): a card a script keeps current under a key. `seq` is the order of first creation (a deleted key put again is
  // new); the card is one JSON column replaced as a whole, `checked_at` moves on every put, `updated_at` only when the card changed.
  `
  CREATE TABLE pins (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    key TEXT NOT NULL UNIQUE,
    request_json TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    checked_at TEXT NOT NULL
  );
  `,
  // An ask of origin `reply` belongs to the memo whose reply held its `iris-ask` fence and to that memo's conversation; an ask a sender
  // put with `POST /asks` is `api` and has neither. `memo_id` is the read model of `Memo.replyAsk`.
  `
  ALTER TABLE asks ADD COLUMN origin TEXT NOT NULL DEFAULT 'api' CHECK (origin IN ('api', 'reply'));
  ALTER TABLE asks ADD COLUMN memo_id TEXT;
  ALTER TABLE asks ADD COLUMN thread_id TEXT;
  CREATE INDEX asks_memo ON asks (memo_id) WHERE memo_id IS NOT NULL;
  CREATE INDEX asks_thread_open ON asks (thread_id, state) WHERE thread_id IS NOT NULL;
  `,
  // The model preset (`memo/presets.ts`) a memo's turn runs on, and the one its thread's Hermes session runs on now. NULL: none
  // configured, or the row is from before presets.
  `
  ALTER TABLE memos ADD COLUMN preset TEXT;
  ALTER TABLE threads ADD COLUMN preset TEXT;
  `,
  // The steps of a memo's turn (`memo/step-label.ts`) as a JSON array: title, detail, state and duration of each tool the agent ran.
  // NULL: the row is from before steps were kept, or `act` has not run.
  `
  ALTER TABLE memos ADD COLUMN activity_json TEXT;
  `,
  // The pictures a memo came with (`media/images.ts`) as a JSON array of id, width and height. NULL: none. The stored copies live as
  // long as a memo names them (`media/referrers.ts`).
  `
  ALTER TABLE memos ADD COLUMN images_json TEXT;
  `,
  // Topics (`src/topic/`): named folders for conversations. A memo carries its topic (`topic_id`, null: none), which the topic store keeps
  // equal across the live and deleted memos of a thread; `topic_left_at` is when it last left one (retention grants it a grace period, `memo/memo.ts`
  // `TOPIC_GRACE_MS`), `suggested_topic_id` the topic the first turn's summary call named, and `topic_dismissed` that the owner turned the suggestion down.
  `
  CREATE TABLE topics (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    emoji TEXT NOT NULL,
    position INTEGER NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
  );
  ALTER TABLE memos ADD COLUMN topic_id TEXT;
  ALTER TABLE memos ADD COLUMN topic_left_at TEXT;
  ALTER TABLE memos ADD COLUMN suggested_topic_id TEXT;
  ALTER TABLE memos ADD COLUMN topic_dismissed INTEGER NOT NULL DEFAULT 0;
  CREATE INDEX memos_topic ON memos (topic_id) WHERE topic_id IS NOT NULL;
  `,
  // Posts (`src/post/`): a message an agent put into a conversation. It is a memo row (its body the reply) plus this row with
  // the sender; `(caller, key)` makes a create idempotent per token. A standing conversation is the thread of a sender's
  // `(sender, conversation)`; `read_seq` is the shared read mark, the newest memo `seq` read.
  `
  CREATE TABLE posts (
    memo_id TEXT PRIMARY KEY REFERENCES memos (id) ON DELETE CASCADE,
    caller TEXT NOT NULL,
    key TEXT,
    hash TEXT NOT NULL,
    sender TEXT NOT NULL,
    quiet INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
  );
  CREATE UNIQUE INDEX posts_key ON posts (caller, key) WHERE key IS NOT NULL;
  CREATE INDEX posts_caller_at ON posts (caller, created_at);
  ALTER TABLE threads ADD COLUMN sender TEXT;
  ALTER TABLE threads ADD COLUMN conversation TEXT;
  ALTER TABLE threads ADD COLUMN read_seq INTEGER NOT NULL DEFAULT 0;
  CREATE UNIQUE INDEX threads_conversation ON threads (sender, conversation) WHERE conversation IS NOT NULL;
  `,
  // Calls (`src/call/`): a live voice session. A call is a memo row (kind `call`, the call's one entry in its conversation) plus this
  // row; its own speech is `call_messages`, and `call_tasks` names the Hermes turns it handed out (with the exchanges that go in front).
  `
  CREATE TABLE calls (
    memo_id TEXT PRIMARY KEY REFERENCES memos (id) ON DELETE CASCADE,
    device TEXT NOT NULL,
    language TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN ('live', 'ended')),
    reason TEXT,
    seconds REAL,
    cost_usd REAL,
    door_session TEXT,
    started_at TEXT NOT NULL,
    ended_at TEXT
  );
  CREATE INDEX calls_live ON calls (state) WHERE state = 'live';
  CREATE TABLE call_messages (
    call_id TEXT NOT NULL REFERENCES calls (memo_id) ON DELETE CASCADE,
    seq INTEGER NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('owner', 'voice')),
    content TEXT NOT NULL,
    created_at TEXT NOT NULL,
    PRIMARY KEY (call_id, seq)
  );
  CREATE TABLE call_tasks (
    memo_id TEXT PRIMARY KEY,
    call_id TEXT NOT NULL REFERENCES calls (memo_id) ON DELETE CASCADE,
    preface TEXT,
    created_at TEXT NOT NULL
  );
  `,
  // The chat line elsewhere a post came from (`ChatRef` as JSON), NULL when it named none.
  `ALTER TABLE posts ADD COLUMN chat_json TEXT;`,
  // 1 when the owner stopped the memo's turn; NULL before `act`.
  `ALTER TABLE memos ADD COLUMN stopped INTEGER;`,
  // The receiver a memo names instead of Hermes (`Receiver` as JSON), the chat line the factory stored it as (`ChatRef`)
  // and when a Hermes turn told its session of it.
  `ALTER TABLE memos ADD COLUMN to_json TEXT;
   ALTER TABLE memos ADD COLUMN sent_chat_json TEXT;
   ALTER TABLE memos ADD COLUMN chat_told_at TEXT;`,
  // The call's warm-up turn: `pending` from the start, `done` once it ended, with its estimated cost (NULL when none is known).
  // NULL: the call sent none, or is older than this.
  `ALTER TABLE calls ADD COLUMN warm_up TEXT;
   ALTER TABLE calls ADD COLUMN warm_up_cost_usd REAL;`,
  // What a retry of a call's turn would delete with its step rows: the cost the earlier attempts reported, and 1 when one of them
  // reported none.
  `ALTER TABLE call_tasks ADD COLUMN retried_cost_usd REAL NOT NULL DEFAULT 0;
   ALTER TABLE call_tasks ADD COLUMN retried_unknown INTEGER NOT NULL DEFAULT 0;`,
  // What the ended call recorded of its own timing (`CallTiming` as JSON); NULL: not timed, or older than this.
  `ALTER TABLE calls ADD COLUMN timing_json TEXT;`,
  // The preset list set over the API (`memo/presets.ts`), which wins over `IRIS_MODEL_PRESETS`, and what a thread's Hermes session
  // runs on (the request as JSON): an entry edited under the same id must still switch the model. NULL: from before this.
  `CREATE TABLE preset_list (
     id INTEGER PRIMARY KEY CHECK (id = 1),
     list_json TEXT NOT NULL,
     updated_at TEXT NOT NULL
   );
   ALTER TABLE threads ADD COLUMN preset_run TEXT;`,
  // 1 while an ended call still waits for its headline (`call/title.ts`): set at its end, cleared by the one attempt that is
  // settled. The calls already ended wait too, which is their one pass; and their entry gets the length the rows show.
  `
  ALTER TABLE calls ADD COLUMN title_pending INTEGER NOT NULL DEFAULT 0;
  UPDATE calls SET title_pending = 1 WHERE state = 'ended';
  UPDATE memos SET audio_seconds = (SELECT c.seconds FROM calls c WHERE c.memo_id = memos.id)
  WHERE id IN (SELECT memo_id FROM calls WHERE state = 'ended');
  `,
];
