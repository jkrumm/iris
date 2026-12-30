.DEFAULT_GOAL := help

# Mini LaunchAgents: iris-server (:7730) and its deploy poller run from the DEDICATED deploy clone
# ~/.iris/app, never this dev checkout (see scripts/mini-deploy.sh, scripts/launch.sh).
APP_DIR      := $(HOME)/.iris/app
DATA_DIR     := $(HOME)/.iris/data
LAUNCHD_DIR  := $(APP_DIR)/launchd
LAUNCHAGENTS := $(HOME)/Library/LaunchAgents
REPO_URL     := https://github.com/jkrumm/iris.git
LABEL        := com.jkrumm.iris
LABEL_DEPLOY := com.jkrumm.iris-deploy
LABEL_CRASHES := com.jkrumm.iris-testflight-crashes
LABEL_BACKUP := com.jkrumm.iris-backup
HEALTH_URL   := http://127.0.0.1:7730/health
AUDIO_DOOR_HEALTH_URL := http://127.0.0.1:7792/health
AGW_HEALTH_URL := http://127.0.0.1:7791/health
LINES        ?= 100

.PHONY: help
help: ## List targets
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  make %-14s %s\n", $$1, $$2}'

# The gate's unit-test commands each run in a factory test slot where there is one (CI has none and runs them bare), one slot per
# command: they sit in three targets with installs, lint and type checks between them, which need no slot. An outer slot makes
# these nested ones no-ops. FACTORY_STEP_CORES: the factory already holds the slot.
SLOT_PROJECT = iris
slot = $(if $(FACTORY_STEP_CORES),,$(if $(shell command -v factory 2>/dev/null),factory slot run --name "$(SLOT_PROJECT) $(1)" --,))
# JUnit for the factory's test results, one file per bun test run, only when FACTORY_JUNIT_DIR is set. The slot sets it after make
# has expanded the recipe, so the shell inside the slot expands it (use within sh -c '...').
junit = $${FACTORY_JUNIT_DIR:+--reporter=junit "--reporter-outfile=$$FACTORY_JUNIT_DIR/$(1).xml"}

# check-apple needs Xcode; it joins `check` only where xcodebuild exists (the Linux CI job has none, apple.yml runs it).
CHECK_APPLE := $(if $(shell command -v xcodebuild 2>/dev/null),check-apple)

.PHONY: check
check: check-server check-contracts check-strings check-web guard check-fragment check-theme $(CHECK_APPLE) ## Everything CI runs except e2e (check-apple joins where Xcode exists)

# The lead's tier (project.yaml `checks.fast`): everything `check` runs except the simulator-free-but-heavy Apple parts, which CI proves on the exact head
# (apple.yml: check-apple, snapshots, uitest on hosted xcode-27; `make merge-guard` demands its green run when the branch touches its paths).
# Web: the Playwright e2e is CI's `web` job (WEB_E2E=0). Theme drift runs everywhere (check-theme, bun only); Apple: swift format lint where swift exists; the swift test of the packages is CI's (apple.yml check-apple, minutes in the Apple slot per lead run), `make test-packages` is the one targeted local run.
CHECK_FAST_APPLE := $(if $(shell command -v swift 2>/dev/null),check-fast-apple)

# check-fast alone picks by changed input (scripts/check-scope.sh): a change that only the Apple side can see skips the server, contracts,
# scripts and web suites. `check` and CI pick nothing.
CHECK_BASE ?= origin/master

.PHONY: check-fast
check-fast: ## Lead tier: server, contracts, strings, web (no e2e), guard, release-note fragment, theme drift, Apple lint (an Apple-only change skips the rest); CI runs the full gate
	@scope=$$(bash scripts/check-scope.sh '$(CHECK_BASE)') || exit 1; \
	case "$$scope" in \
	  apple*) echo "  check-fast: only apple/, .changes/ and AGENTS.md changed against $(CHECK_BASE) ($$scope)"; \
	    $(MAKE) --no-print-directory check-fast-apple-only && { [ "$$scope" != "apple web" ] || $(MAKE) --no-print-directory check-web WEB_E2E=0; } ;; \
	  *) $(MAKE) --no-print-directory check-fast-all ;; \
	esac

.PHONY: check-fast-all
check-fast-all: check-server check-contracts check-strings guard check-fragment check-theme
	$(MAKE) --no-print-directory check-web WEB_E2E=0
	$(if $(CHECK_FAST_APPLE),$(MAKE) --no-print-directory $(CHECK_FAST_APPLE))

# The root install is check-fragment's (changie); uitest-select.test.ts is the one scripts test that reads apple/.
.PHONY: check-fast-apple-only
check-fast-apple-only:
	bun install --frozen-lockfile
	$(MAKE) --no-print-directory check-strings
	$(MAKE) --no-print-directory guard
	$(MAKE) --no-print-directory check-fragment
	@echo "bun test scripts/uitest-select.test.ts"
	@$(call slot,uitest-select) sh -c 'bun test ./scripts/uitest-select.test.ts $(call junit,uitest-select)'
	$(MAKE) --no-print-directory check-theme
	$(if $(CHECK_FAST_APPLE),$(MAKE) --no-print-directory $(CHECK_FAST_APPLE))

.PHONY: check-fast-apple
check-fast-apple:
	$(MAKE) --no-print-directory lint-apple
	@echo "  swift test of the packages is CI's (make test-packages for one targeted local run)"

.PHONY: check-server
check-server: ## basalt-server doctor, bun lint, bun fmt --check, bun check, bun test (server and scripts)
	cd server && bun install --frozen-lockfile
	cd server && bun run pins
	cd server && bunx --no-install basalt-server doctor .
	cd server && bun run lint
	cd server && bun run format:check
	cd server && bun run typecheck
	$(MAKE) --no-print-directory test-server
	bun install --frozen-lockfile
	$(MAKE) --no-print-directory test-scripts

# --timeout 30000 (here and in server/package.json): on a loaded mini a test that takes under 1 s alone passes Bun's 5 s default and
# fails a green tree; the limit only bounds a hang.
# The test steps of project.yaml `steps:`, each one slot named `iris <step>`. The `remote: true` ones run on a Linux step host
# (`server` is `remote: false`, on the mini): they install first and start without a network; there they hold the slot (FACTORY_STEP_CORES), so these run bare.
.PHONY: test-server test-scripts test-web test-strings
test-server: ## server/ unit and integration tests (bun test, coverage floor); installs its own deps (a no-op once installed)
	@echo "cd server && bun run test"
	@cd server && $(call slot,server) sh -c 'bun install --frozen-lockfile && bun run test $(call junit,server)'

test-scripts: ## scripts/ tests (bun test ./scripts/: the directory, not every path that contains "scripts")
	@echo "bun test --parallel=4 --timeout 30000 ./scripts/"
	@$(call slot,scripts) sh -c 'bun test --parallel=4 --timeout 30000 ./scripts/ $(call junit,scripts)'

# CI has no base branch to compare, so there the gate skips itself and the local run is the one that counts.
.PHONY: check-fragment
check-fragment: ## Release-notes gate: a feat/fix commit that changes the apps needs a changie fragment; every pending fragment parses
	bash scripts/check-fragment.test.sh
	bash scripts/check-fragment.sh origin/master
	bun node_modules/changie/npm/changie.js batch 999.0.0 --dry-run >/dev/null

# --- Web renderer (web/, the page the WebView island loads; AGENTS.md "Web renderer") ---
# Screenshot baselines are Linux renders: WEB_VISUAL=1 compares them (default on Linux), 0 runs only the non-visual e2e (network, CSP, height).
WEB_VISUAL ?= $(if $(filter Linux,$(shell uname -s)),1,0)
# WEB_E2E=0 skips Playwright inside check-web (CI's bare `check` job: the `web` job runs the e2e in the Playwright image). check-web installs Chromium itself (no apt).
WEB_E2E ?= 1
# The Playwright image tag must equal the @playwright/test version pinned in web/package.json.
PLAYWRIGHT_VERSION := 1.65.0
PLAYWRIGHT_IMAGE   := mcr.microsoft.com/playwright:v$(PLAYWRIGHT_VERSION)-noble
# Runs the e2e in that image on a copy of the tree, not a bind mount (scripts/web-linux.sh says why).
WEB_LINUX := bash scripts/web-linux.sh $(PLAYWRIGHT_IMAGE)

.PHONY: web-build
web-build: ## Build web/ and sync it into apple/Packages/IrisUI/.../Resources/Artifact (island.* stay); commit the result
	cd web && bun install --frozen-lockfile && bun run sync

.PHONY: check-web
check-web: ## web/: bun lint, bun fmt --check, bun check, unit tests, bundle drift + size budget, Playwright e2e (screenshots only with WEB_VISUAL=1)
	cd web && bun install --frozen-lockfile
	cd web && bun run pins
	cd web && bun run lint
	cd web && bun run format:check
	cd web && bun run typecheck
	$(MAKE) --no-print-directory test-web
	cd web && bun run build:check
	@if [ "$(WEB_E2E)" = "0" ]; then echo "  web e2e skipped (WEB_E2E=0: the CI web job runs it in the Playwright image)"; else \
	  if [ "$(WEB_VISUAL)" = "0" ]; then echo "  web visual snapshots skipped (WEB_VISUAL=0: baselines are Linux renders; make web-check-linux compares them)"; fi; \
	  cd web && bunx playwright install chromium && WEB_VISUAL=$(WEB_VISUAL) bun run test:e2e; \
	fi

.PHONY: web-snapshots
web-snapshots: ## Re-record the Linux screenshot baselines (web/tests/__screenshots__) in the pinned Playwright image
	$(WEB_LINUX) update

.PHONY: web-check-linux
web-check-linux: ## The Linux build must equal the committed bundle, then the e2e with screenshot comparison, in the pinned Playwright image
	$(WEB_LINUX) check

test-web: ## web/ unit tests (bun test src scripts); installs its own deps (a no-op once installed)
	@echo "cd web && bun run test"
	@cd web && $(call slot,web) sh -c 'bun install --frozen-lockfile && bun run test $(call junit,web)'

test-strings: ## String-catalog gate tests (bun test scripts/check-strings.test.ts)
	@echo "bun test scripts/check-strings.test.ts"
	@$(call slot,strings) sh -c 'bun test scripts/check-strings.test.ts $(call junit,strings)'

.PHONY: check-strings
check-strings: ## String catalogs: every key translated to de, none stale, no hard-coded user-facing literal (needs only bun)
	bun scripts/check-strings.ts

.PHONY: check-contracts
check-contracts: ## contracts/schema equals the TypeBox export, fixtures validate, manifest covers every route
	cd server && bun install --frozen-lockfile
	cd server && bun run contracts:check

.PHONY: contracts
contracts: ## Regenerate contracts/schema from the TypeBox schemas
	cd server && bun run contracts:export

.PHONY: format
format: ## Apply bun fmt
	cd server && bun run format

.PHONY: merge-guard
merge-guard: ## Before merging a PR: rebased on origin/master, master's last check.yml run green (MERGE_GUARD_ARGS=--allow-red only to fix a red master)
	@bun scripts/merge-guard.ts $(MERGE_GUARD_ARGS)

.PHONY: guard
guard: ## Public-repo guard: no IPs, tailnet/real hostnames or token shapes in tracked files
	bun scripts/public-guard.ts

.PHONY: mockups
mockups: ## Regenerate docs/design tokens.css and render every mockup to docs/design/renders/ (headless Chrome)
	bun docs/design/mockups/gen-tokens.ts
	bun docs/design/render.ts

.PHONY: mini-setup
mini-setup: ## Clone/update the deploy clone, install deps, install the LaunchAgents
	@mkdir -p "$(DATA_DIR)"
	@if [ -d "$(APP_DIR)/.git" ]; then \
	  echo "  updating existing clone at $(APP_DIR)"; \
	  git -C "$(APP_DIR)" fetch origin master && git -C "$(APP_DIR)" reset --hard origin/master; \
	else \
	  echo "  cloning $(REPO_URL) -> $(APP_DIR)"; \
	  git clone --branch master "$(REPO_URL)" "$(APP_DIR)"; \
	fi
	cd "$(APP_DIR)/server" && bun install --frozen-lockfile --production
	@chmod +x "$(APP_DIR)"/scripts/*.sh
	$(MAKE) -C "$(APP_DIR)" launchd-install
	@# What setup just started IS the deployed build; without the marker the poller's first tick
	@# would diff from the empty tree and restart a freshly started service for nothing.
	@git -C "$(APP_DIR)" rev-parse HEAD > "$(HOME)/.iris/deployed-sha"

.PHONY: launchd-install
launchd-install: ## Render the plist templates (__HOME__ substituted) and (re)load the four LaunchAgents
	@mkdir -p "$(LAUNCHAGENTS)" "$(HOME)/Library/Logs"
	@sed "s|__HOME__|$(HOME)|g" "$(LAUNCHD_DIR)/$(LABEL).plist.template" > "$(LAUNCHAGENTS)/$(LABEL).plist"
	@sed "s|__HOME__|$(HOME)|g" "$(LAUNCHD_DIR)/$(LABEL_DEPLOY).plist.template" > "$(LAUNCHAGENTS)/$(LABEL_DEPLOY).plist"
	@sed "s|__HOME__|$(HOME)|g" "$(LAUNCHD_DIR)/$(LABEL_CRASHES).plist.template" > "$(LAUNCHAGENTS)/$(LABEL_CRASHES).plist"
	@sed "s|__HOME__|$(HOME)|g" "$(LAUNCHD_DIR)/$(LABEL_BACKUP).plist.template" > "$(LAUNCHAGENTS)/$(LABEL_BACKUP).plist"
	@domain="gui/$$(id -u)"; \
	for label in $(LABEL) $(LABEL_DEPLOY) $(LABEL_CRASHES) $(LABEL_BACKUP); do \
	  launchctl bootout "$$domain/$$label" 2>/dev/null || true; \
	  attempts=0; \
	  until launchctl bootstrap "$$domain" "$(LAUNCHAGENTS)/$$label.plist"; do \
	    attempts=$$((attempts + 1)); \
	    if [ "$$attempts" -ge 70 ]; then echo "failed to bootstrap $$label after $$attempts attempts" >&2; exit 1; fi; \
	    sleep 1; \
	  done; \
	done
	@rm -f "$(HOME)/.iris/launchd-pending"
	@echo "installed $(LABEL), $(LABEL_DEPLOY), $(LABEL_CRASHES), $(LABEL_BACKUP)"

.PHONY: launchd-uninstall
launchd-uninstall: ## Unload and remove the four LaunchAgents
	@launchctl bootout "gui/$$(id -u)/$(LABEL_BACKUP)" 2>/dev/null || true
	@launchctl bootout "gui/$$(id -u)/$(LABEL_CRASHES)" 2>/dev/null || true
	@launchctl bootout "gui/$$(id -u)/$(LABEL_DEPLOY)" 2>/dev/null || true
	@launchctl bootout "gui/$$(id -u)/$(LABEL)" 2>/dev/null || true
	@rm -f "$(HOME)/.local/state/jobs/$(LABEL_DEPLOY).json" "$(HOME)/.local/state/jobs/$(LABEL_CRASHES).json" "$(HOME)/.local/state/jobs/$(LABEL_BACKUP).json"
	@rm -f "$(LAUNCHAGENTS)/$(LABEL_DEPLOY).plist" "$(LAUNCHAGENTS)/$(LABEL).plist" "$(LAUNCHAGENTS)/$(LABEL_CRASHES).plist" "$(LAUNCHAGENTS)/$(LABEL_BACKUP).plist"
	@echo "removed $(LABEL), $(LABEL_DEPLOY), $(LABEL_CRASHES), $(LABEL_BACKUP)"

.PHONY: launchd-status
launchd-status: ## launchctl state for the LaunchAgents + curl /health
	@launchctl print "gui/$$(id -u)/$(LABEL)" 2>&1 | head -n 30
	@echo ""
	@launchctl print "gui/$$(id -u)/$(LABEL_DEPLOY)" 2>&1 | head -n 20
	@echo ""
	@launchctl print "gui/$$(id -u)/$(LABEL_CRASHES)" 2>&1 | head -n 20
	@echo ""
	@launchctl print "gui/$$(id -u)/$(LABEL_BACKUP)" 2>&1 | head -n 20
	@echo ""
	@curl -s $(HEALTH_URL) || echo "$(HEALTH_URL) unreachable"
	@echo ""

.PHONY: launchd-restart
launchd-restart: ## Kickstart (restart) the server; refuses while a memo is mid-step or a take is in progress unless FORCE=1
	@if [ -z "$(FORCE)" ]; then \
	  n=$$(curl -sf --max-time 3 $(HEALTH_URL) 2>/dev/null | jq -r '.inflight // 0' 2>/dev/null || echo 0); \
	  if [ "$${n:-0}" != "0" ]; then echo "refusing to restart: $$n memo(s) in flight or take(s) in progress; FORCE=1 make launchd-restart to restart anyway"; exit 1; fi; \
	fi
	@d="$$HOME/.local/state/devhost/deliberate-restart"; mkdir -p "$$d" && date +%s >> "$$d/$(LABEL)" || true
	@launchctl kickstart -k "gui/$$(id -u)/$(LABEL)"
	@echo "restarted $(LABEL)"

.PHONY: launchd-logs
launchd-logs: ## Tail the iris LaunchAgent logs on this machine
	@tail -n 100 -f "$(HOME)/Library/Logs/iris.log" "$(HOME)/Library/Logs/iris.err" "$(HOME)/Library/Logs/iris-deploy.log" "$(HOME)/Library/Logs/iris-testflight-crashes.log" "$(HOME)/Library/Logs/iris-backup.log"

.PHONY: backup
backup: ## Back up iris.db now (the daily job's run: dump, verify, keep 14, mirror to the backups share)
	@"$(HOME)/.local/bin/jobrun" $(LABEL_BACKUP) --owner iris --every 86400 --timeout 600 -- bun "$(APP_DIR)/scripts/db-backup.ts"

.PHONY: testflight-crashes
testflight-crashes: ## Read TestFlight crash reports now and file an Issue per new one (the hourly job's run; ARGS="--dry-run" prints only)
	@"$(HOME)/.local/bin/jobrun" $(LABEL_CRASHES) --owner iris --every 3600 --timeout 600 -- bun "$(APP_DIR)/scripts/testflight-crashes.ts" $(ARGS)

.PHONY: testflight-crashes-baseline
testflight-crashes-baseline: ## Mark every TestFlight crash report that exists now as seen, filing none (once, before the first hourly run)
	@bun "$(APP_DIR)/scripts/testflight-crashes.ts" --baseline

# Repo contract (dotfiles/docs/agent-platform.md): `check` above; deploy, probe, read logs.

.PHONY: deploy
deploy: ## Run the app clone's mini-deploy.sh once, now (the poller's tick: same jobrun lock, same record)
	@"$(HOME)/.local/bin/jobrun" $(LABEL_DEPLOY) --owner iris --every 120 --timeout 1800 --lock iris-deploy -- "$(APP_DIR)/scripts/mini-deploy.sh"

.PHONY: verify
verify: ## Probe production: exit 0 iff /health answers ok and no launchd change is pending
	@if [ -f "$(HOME)/.iris/launchd-pending" ]; then echo "  launchd/ templates changed since the last install: run make launchd-install on the mini"; exit 1; fi
	@curl -fsS --max-time 5 $(HEALTH_URL) | grep -q '"status":"ok"' \
		|| { echo "  iris not healthy ($(HEALTH_URL))"; exit 1; }
	@echo "  iris healthy ($(HEALTH_URL))"
	@curl -fsS --max-time 5 $(AUDIO_DOOR_HEALTH_URL) | grep -Eq '"status" *: *"ok"' \
		|| { echo "  audio door not healthy ($(AUDIO_DOOR_HEALTH_URL))"; exit 1; }
	@echo "  audio door healthy ($(AUDIO_DOOR_HEALTH_URL))"
	@curl -fsS --max-time 5 $(AGW_HEALTH_URL) | grep -Eq '"status" *: *"ok"' \
		|| { echo "  agent-workflows host not healthy ($(AGW_HEALTH_URL))"; exit 1; }
	@echo "  agent-workflows host healthy ($(AGW_HEALTH_URL))"

.PHONY: version
version: ## Print the deployed commit sha (one line, read-only; what the factory checks a shipped commit against)
	@cat "$(HOME)/.iris/deployed-sha" 2>/dev/null || { echo "unknown (no deploy recorded: make deploy)" >&2; exit 1; }

.PHONY: logs
logs: ## Bounded tail (last $(LINES) lines) of the production logs, then exits (no -f)
	@tail -n $(LINES) "$(HOME)/Library/Logs/iris.log" "$(HOME)/Library/Logs/iris.err" "$(HOME)/Library/Logs/iris-deploy.log"

.PHONY: smoke
smoke: ## Send a real German recording end to end (IRIS_URL=https://iris.mini.<domain> AUDIO=<file>); needs the mini
	@./scripts/smoke.sh

.PHONY: smoke-call
smoke-call: ## A call on a second server with the audio door (its replay; LIVE=1 a real, paid session) and the real Hermes; needs the mini
	secrets-run run --env-file=.env.local.tpl --env-file=.env.mini.tpl -- bun scripts/call-smoke.ts $(if $(LIVE),--live)

.PHONY: e2e
e2e: ## Pipeline end to end against a fake-booted server
	bun scripts/e2e.ts

# Questions, pins and documents end to end against a fake-booted server, then every artifact rendered through web/ into .artifacts/demo/index.html.
# The page it needs is the Vite build of web/ (untracked web/dist, not the committed bundle), rendered in the Chromium web/ installs for its own tests.
.PHONY: demo
demo: ## Questions, pins and documents end to end, rendered into one page of pictures (.artifacts/demo/index.html); APPS=<dir> adds the pictures of demo-apple
	cd server && bun install --frozen-lockfile
	cd web && bun install --frozen-lockfile && bunx playwright install chromium && bun run build
	bun scripts/demo.ts$(if $(APPS), --apps $(APPS))

# The real iPhone and Mac apps against that server, a picture at each step of the Agents scenarios (scripts/demo-apps.ts, XCUITest class
# AgentsDemoUITests, MacSnapshotRun `-IrisMacDemo`) into .artifacts/demo-apps. Hosted CI renders (.github/workflows/demo-apps.yml), never
# the mini: the Mac app runs on the real client and writes into its own data directory.
.PHONY: demo-apple-build demo-apple-build-ios demo-apple-build-mac demo-apple-walk demo-apple
demo-apple-build-ios: generate ## The iPhone app built for testing, CI only (the workflow saves the cache after it)
	@if [ -z "$$CI" ]; then echo "  make demo-apple is CI's job (.github/workflows/demo-apps.yml): hosted runners render the apps, not the mini."; exit 1; fi
	cd server && bun install --frozen-lockfile
	$(XCB_RETRY) $(XCB) -scheme Iris -destination '$(SIM_DEST)' build-for-testing

demo-apple-build-mac: generate ## The Mac app built, CI only
	@if [ -z "$$CI" ]; then echo "  make demo-apple is CI's job (.github/workflows/demo-apps.yml): hosted runners render the apps, not the mini."; exit 1; fi
	cd server && bun install --frozen-lockfile
	$(XCB_RETRY) $(XCB) -scheme IrisMac -destination 'platform=macOS' build

demo-apple-build: demo-apple-build-ios demo-apple-build-mac ## Both builds the demo walk needs, CI only

demo-apple-walk: ## The walk of the apps against the demo server on the builds above, CI only; ARGS="--scene de-dark" or "--only mac" runs part
	@if [ -z "$$CI" ]; then echo "  make demo-apple is CI's job (.github/workflows/demo-apps.yml): hosted runners render the apps, not the mini."; exit 1; fi
	bun scripts/demo-apps.ts --destination '$(SIM_DEST)' --derived-data '$(DD)' $(if $(XCB_RETRY),--retry '$(XCB_RETRY)') $(ARGS)

demo-apple: demo-apple-build ## The real iPhone and Mac apps against the demo server, pictures in .artifacts/demo-apps (CI only)
	@$(MAKE) --no-print-directory demo-apple-walk

# The Apple targets and variables live in apple/Makefile.mk: apple.yml filters on that file, so a web or server Makefile edit does not run the Apple jobs.
include apple/Makefile.mk
