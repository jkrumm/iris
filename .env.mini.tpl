# Mini overlay — the LaunchAgent instance. Layered on .env.local.tpl:
#   secrets-run run --env-file=.env.local.tpl --env-file=.env.mini.tpl -- ...
# Last file wins per key. See scripts/launch.sh. IRIS_DATA can't live here (templates can't
# expand $HOME), so launch.sh exports it.

PORT=7730
# Loopback only: Caddy (iris.test / iris.mini.<domain>) is the one door.
HOST=127.0.0.1
NODE_ENV=production

# A memo can name a factory chat as its receiver (`to`): Iris's caller token there, sent to `FACTORY_URL`.
FACTORY_CALLER_TOKEN=op://mini/software-factory/FACTORY_IRIS_CALLER_TOKEN

# Same service name the server defaults to; host.name says where it runs.
OTEL_SERVICE_NAME=iris-server
IRIS_HOST_NAME=mini

# Voice calls (`on` | `off`): a live session at the audio door, billed by the minute. The apps draw no call button while off
# (`GET /v1/capabilities`). A change here needs a server restart.
IRIS_CALLS=on
# Today's and tomorrow's appointments (the `argo` CLI) in the context a call starts with, so the voice answers those at once.
IRIS_AGENDA=argo
# The `argo` CLI's token, so it renders no template of its own at each call start: that took up to 3 s and missed the budget.
ARGO_TOKEN=op://common/api/SECRET

# APNs (paid team, 2026-11-04): the team-wide token key from the `apple-developer` item. The .p8 field holds the PEM on
# one line (1Password turns its newlines into spaces); `normalizePem` rebuilds it. The topic is the app's bundle id.
APNS_KEY_P8=op://mini/apple-developer/apns-key-p8
APNS_KEY_ID=op://mini/apple-developer/apns-key-id
APNS_TEAM_ID=op://mini/apple-developer/team-id
APNS_TOPIC=com.jkrumm.iris

# Model presets (`server/src/memo/presets.ts`, `GET /v1/presets`): what a memo can ask Hermes for. One line of JSON, exactly one
# default; every model must already be listed under the gateway provider in Hermes's config.yaml. Unset: no presets, Hermes gets no
# model request. A change here needs a server restart. A preset that moves to another model takes a new id: a conversation stored on
# the old id then locks the new model on its next turn, where the same id would keep the old model.
IRIS_MODEL_PRESETS=[{"id":"alltag","label":"Standard","detail":"Schnell, für den Alltag","provider":"gateway-anthropic","model":"claude-sonnet-5-6","effort":"low","default":true},{"id":"klug","label":"Klug","detail":"Denkt länger nach, für schwierigere Fragen","provider":"gateway-anthropic","model":"claude-sonnet-5-6","effort":"medium"},{"id":"tiefgang","label":"Gründlich","detail":"Stärkstes Modell, für knifflige Fragen","provider":"gateway-anthropic","model":"claude-opus-5-6","effort":"low"}]
