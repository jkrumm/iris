# Connect an agent to Iris

Iris gives an agent three things. **Asks** put a question to the owner, who answers on his phone. **Pins** are cards the agent keeps current. **Posts** put a message into a conversation, which the owner can answer. All take pictures. The agent calls Iris over HTTP with its own token. Iris never calls the agent back: it reads an ask's answer by polling or long-polling.

The examples send as `builder`. Every route and field named here is in `contracts/manifest.json` and `contracts/schema`; `scripts/integrations.test.ts` runs the examples against a fake-booted server.

## Get a token

The server reads `IRIS_DEVICE_TOKENS` at boot: `token=name,token=name`. Add one entry per agent. A token is 32 characters or more with no whitespace; the name is letters, digits, `-` and `_`. The name identifies the caller: Iris takes it from the token, never from the body. The body's `from` is the name the owner sees on the card. Keep the token in your agent's secret store.

```sh
export IRIS_URL=<your-server-url>
export IRIS_TOKEN=<your-token>
```

Every call sends `authorization: Bearer $IRIS_TOKEN`.

## Ask a question

Post the question. The response is the ask; set `ASK_ID` to its `id` for the calls below. `DEADLINE` is a UTC time after now, for example `date -u -v+1H +%Y-%m-%dT%H:%M:%S.000Z` on macOS. At the earlier of `fallback.at` and `expiresAt` an unanswered ask closes as `lapsed`. Iris applies nothing: when you read `state: lapsed`, carry out your `fallback` option yourself.

```sh
curl -fsS -X POST "$IRIS_URL/v1/asks" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: application/json" \
  --data-binary @- <<JSON
{
  "key": "deploy-1742",
  "from": "builder",
  "question": "Deploy build 1742 to production?",
  "context": "All checks are green. Recommend deploying: the build carries the upload retry fix.",
  "options": [
    {"id": "deploy", "label": "Deploy now", "detail": "Starts the rollout; about four minutes.", "recommended": true},
    {"id": "wait", "label": "Wait until tomorrow", "detail": "Keeps the current build live."},
    {"id": "discard", "label": "Discard the build", "destructive": true}
  ],
  "fallback": {"option": "wait", "at": "$DEADLINE"},
  "expiresAt": "$DEADLINE"
}
JSON
```

Wait for the answer. The call holds until the owner answers, the ask is withdrawn or lapses, or 600 seconds pass. After 600 seconds the ask is still `open`: call again.

```sh
curl -fsS "$IRIS_URL/v1/asks/$ASK_ID?wait=600" \
  -H "authorization: Bearer $IRIS_TOKEN"
```

Read `state` and `answer.option`. `answer.text` holds typed text when the ask took any.

Report the outcome when the work is done. It shows on the closed card. A 409 means the ask is still open.

```sh
curl -fsS -X POST "$IRIS_URL/v1/asks/$ASK_ID/outcome" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: application/json" \
  --data-binary @- <<JSON
{"text": "Deployed; the rollout finished in four minutes.", "tone": "success"}
JSON
```

`tone` is `neutral`, `info`, `success`, `warning` or `danger`. To withdraw an open ask whose answer came elsewhere, call `DELETE /v1/asks/:id`.

## Keep a pin current

A pin is a card under a key: a `title`, one `summary` line and `content`, either markdown (200 KiB) or a show spec (64 KiB). A key is 1 to 64 of `a-z`, `0-9`, `.`, `_` and `-`. PUT the key to replace the card; the same body again only moves `checkedAt`. With `staleAfter` (60 to 2592000 seconds) the card reads `stale` once no PUT arrives in time. A server holds 20 pins; replacing one always works.

```sh
curl -fsS -X PUT "$IRIS_URL/v1/pins/deploy-queue" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: application/json" \
  --data-binary @- <<JSON
{
  "title": "Deploy queue",
  "from": "builder",
  "summary": "2 waiting, 1 running",
  "tone": "info",
  "content": {"format": "markdown", "content": "## Queue\n\n- Build 1742: waiting for the owner\n- Build 1741: running"},
  "staleAfter": 3600
}
JSON
```

A show spec is one block (`table`, `chart`, `stat`, `list`, `callout`, `meters`) or a `board` of up to six. The contract is `contracts/schema/artifacts.show-spec.json`. Two blocks suit a compact status card:

- `meters`: one row of about 30 px each (more where a narrow column puts the number under its bar), `{label, tone?, cells, note?, time?}`. A `cell` is `{value: 0..1, text}` (a meter and its text) or `{text}`. With `columns` the block has a head line (one name per cell, plus one for the time column when a row has a `time`); without it each row is a progress row: the label, the quiet `note` under it (in the tone's colour) and a meter with its text, such as `31/39`. A `time` in the past is left out.
- `chart` (`line` or `area`) with `"xKind": "time"`: `x` holds ISO 8601 instants with a zone in ascending order, and the axis labels one day each (Thu, Fri), full hours under two days and dates above two weeks, in the reader's language. Points show only on a tap. A series `tone` gives its line the colour of the meter row with the same tone. A chart of several series has a legend; `"legend": false` hides the legend box when the rows beside the chart already name the series. A hidden-legend line chart still tells its series apart without colour: each line has its own dash and its name stands at its last point.

```sh
curl -fsS -X PUT "$IRIS_URL/v1/pins/usage" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: application/json" \
  --data-binary @- <<JSON
{
  "title": "Usage",
  "from": "builder",
  "summary": "builder 48 %",
  "content": {
    "type": "board",
    "blocks": [
      {
        "type": "meters",
        "columns": ["5 hours", "Week", "Resets in"],
        "rows": [
          {
            "label": "builder",
            "tone": "success",
            "cells": [{"value": 0.48, "text": "48 %"}, {"value": 0.07, "text": "7 %"}],
            "time": "2099-01-01T12:00:00Z"
          },
          {
            "label": "reports",
            "tone": "info",
            "cells": [{"text": "no limit"}, {"value": 0.01, "text": "1 %"}],
            "time": "2099-01-06T12:00:00Z"
          }
        ]
      },
      {
        "type": "chart",
        "kind": "line",
        "xKind": "time",
        "unit": "%",
        "x": ["2026-12-15T00:00:00Z", "2026-12-16T00:00:00Z", "2026-12-17T00:00:00Z"],
        "series": [
          {"name": "builder", "tone": "success", "values": [20, 35, 48]},
          {"name": "reports", "tone": "info", "values": [0, 1, 1]}
        ]
      }
    ]
  },
  "staleAfter": 3600
}
JSON
```

## Send a post

A post is a message the owner did not ask for: a finished report, the result of a long job, something noticed. It lands in his chats as a conversation with a push, and he can answer it by voice or text. A question with a decision in it is an ask, not a post.

```sh
curl -fsS -X POST "$IRIS_URL/v1/posts" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: application/json" \
  --data-binary @- <<JSON
{
  "from": "builder",
  "title": "Builds this week",
  "body": "Fourteen builds, one failed.\n\n| day | builds | failed |\n|-|-|-|\n| Mon | 6 | 0 |\n| Tue | 8 | 1 |",
  "conversation": "builds-weekly",
  "key": "builds-week-11"
}
JSON
```

The answer is `{id, conversationId, createdAt}`: 201 when the post is new, 200 when the same `key` and body were sent before, 409 when the key holds another body.

- `from` (up to 40 characters) is the sender's name above the message. `title` titles a new conversation and the push; without it the first line of the body does.
- `body` is Markdown of 64 KiB at most. A table or chart goes in an `iris-show` fence, a long document in an `iris-doc` fence, as in [artifact-authoring](artifact-authoring.md); a picture goes inside an `iris-doc` document.
- `conversation` (up to 64 characters) collects the posts of a standing subject in one conversation of your token; without it every post opens its own.
- `replyTo` is the id of the memo the post answers, read from the `[Memo: …]` line at the end of the message the assistant got. The post lands in that memo's conversation, which wins over `conversation`. If the memo is gone or has no usable conversation, `conversation` applies; without it, the answer is 404.
- `chat` is `{number, message, title, url}`: the line of a chat elsewhere that the answer came from; `url` is http(s).
- `notify` is `push` (the default) or `quiet`. While the owner is at his Mac, the Mac shows the post and the phone stays silent.
- A token may send 60 posts an hour (429 beyond).

The answer to a post goes to the assistant behind Iris, not back to the sender.

## Send a picture

Upload the picture as raw bytes: a PNG, JPEG or WebP of 10 MB at most. The response is `{ref, width, height}`. The same bytes always give the same `ref`.

```sh
curl -fsS -X POST "$IRIS_URL/v1/uploads" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: image/png" \
  --data-binary @status.png
```

Set `IMAGE_REF` to the `ref`, then put it in a markdown image in a pin, in a document or in an ask's `context`. Iris inlines the picture when it reads the card.

```sh
curl -fsS -X PUT "$IRIS_URL/v1/pins/deploy-status" \
  -H "authorization: Bearer $IRIS_TOKEN" \
  -H "content-type: application/json" \
  --data-binary @- <<JSON
{"title": "Build status", "from": "builder", "content": {"format": "markdown", "content": "![Build 1742 status]($IMAGE_REF)"}}
JSON
```

Documents with tables, charts or HTML are written as in [artifact-authoring](artifact-authoring.md).

## Write a question that can be answered in ten seconds

The owner reads the question on a Lock Screen and taps once. Write it so the tap needs nothing else:

- **Stands alone.** The question names what it is about. `context` opens with why it is asked now.
- **One decision per question.** Two decisions are two asks.
- **Options are actions.** "Deploy now", not "Yes" or "No". At most five options, each label 40 characters at most.
- **Each detail says what happens next.** "Starts the rollout; about four minutes", not "Deploys".
- **One recommendation, with its reason in `context`.** Mark it `recommended`.
- **Say what happens without an answer.** `fallback` names a safe option. A destructive option is refused as a fallback.
- **Mark what cannot be undone.** `destructive: true` on that option.

The question is 160 characters at most. The first ask above is a good example. Two more:

```json
{"key": "weekly-focus", "from": "reports", "question": "What should next week's report focus on?", "text": "required"}
```

```json
{"key": "quota-raise", "from": "reports", "question": "Raise the monthly quota to 500 runs?", "context": "412 of 400 runs used this month; the quota resets Friday. Recommend raising: the overage is 12 runs.", "options": [{"id": "raise", "label": "Raise to 500", "recommended": true}, {"id": "keep", "label": "Keep 400"}], "text": "none"}
```

One bad question, and its correction:

```json
{"key": "deploy", "from": "builder", "question": "Should we deploy?", "options": [{"id": "yes", "label": "Yes"}, {"id": "no", "label": "No"}]}
```

It names no build, its options are not actions, and it gives no reason, no detail and no fallback. The correction is the first ask above.
