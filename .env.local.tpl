# Local/base secrets template — consumed via `secrets-run` (drop-in `op run` shim; see server's
# `dev` script and scripts/launch.sh). Substitutes only whole-value op:// refs.
# Public repo: hostnames live in 1Password, never here. New refs go into
# dotfiles-private/headless.refs, then `make secrets-seed` on the MacBook.

PORT=7730

# `token=device,token=device` (token: 32+ characters, else the boot fails); the `smoke` entry is what `make smoke` uses.
IRIS_DEVICE_TOKENS=op://mini/iris/device-tokens

# agent-workflows audio door (STT + TTS): loopback, with the version segment. The caller token is not
# a secret ref: scripts/launch.sh reads the `iris=` line of ~/.agent-workflows/data/door-tokens into AUDIO_DOOR_TOKEN.
AUDIO_DOOR_URL=http://127.0.0.1:7792/v1

# agent-workflows host (triage, the summarize step): loopback; the bearer is the host's API secret.
AGW_URL=http://127.0.0.1:7791
AGW_API_SECRET=op://mini/agent-workflows/API_SECRET

# The software factory's read of an artifact's title (iris-doc artifact=<id>): loopback, its read token (read-only by policy)
# and the Console's base, where the apps open a factory card (a hostname: it lives in 1Password only).
FACTORY_URL=http://127.0.0.1:7793
FACTORY_READ_TOKEN=op://mini/software-factory/FACTORY_READ_TOKEN
FACTORY_CONSOLE_URL=op://mini/iris/factory-console-url

# Hermes API server. scripts/launch.sh composes HERMES_URL from host + port (templates
# substitute whole values only).
HERMES_HOST=op://hermes/gateway/host
HERMES_PORT=8642
HERMES_TOKEN=op://hermes/gateway/api-server-key
