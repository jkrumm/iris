#!/bin/zsh
# iris/scripts/release-hooks.sh — the poller's release hooks (Wave 22). `mini-deploy.sh` runs `release-hooks.sh <sha>` on every tick whose
# master SHA is deployed (CI-green gated there); this starts at most one detached release per hook, never inline: the poller's own jobrun
# deadline is 1800 s and it must stay fast.
#
#   release-hooks.sh <sha>                    decide per hook, start detached jobs (DRY_RUN=1: print what would start, change nothing)
#   release-hooks.sh --run <hook> <sha>       the detached job itself: release tree at <sha>, Apple slot, make target, marker on success
#
# Hooks (name, switch in ~/.iris/release.env, make target, marker):
#   testflight  TESTFLIGHT=1   `make testflight UPLOAD=1`   ~/.iris/testflight-sha
#   mac         MAC_RELEASE=1  `make mac-release IDENTITY=developer-id`  ~/.iris/mac-release-sha   (only when the Makefile has the target)
# `~/.iris/release.env` is untracked and holds only those switches; absent or a switch not `1` = hook off (logged as skipped, once per tick).
# A hook is DUE when apple/** changed since its marker's SHA AND the SHA holds a release-note fragment (.changes/unreleased/*.yaml) the marker's SHA does
# not: a bump or a test change has nothing to tell and starts no build. Fallback for both hooks: apple/** changed without a new fragment and the marker is
# older than 7 days, so a dependency or security fix still ships. TestFlight also rebuilds weekly without any change (builds expire after 90 days); a Mac
# release with no apple/** change is never due. A tick that skips for lack of a fragment logs why once per SHA (<hook>-skip-logged in RELEASE_HOME).
# A due hook releases only a SHA whose Apple tests are green (apple.yml, not the check.yml the poller gates the deploy on): the newest SHA up to
# the deployed one, not behind the marker, whose newest completed run is a success and that a successful full run (schedule or workflow_dispatch,
# the factory's batch runs among them) on it or an ancestor covers with no red run in between (a PR run tests only what its branch touched, so it
# clears nothing; a run cancelled with no job is neither, and so is a nightly that chose no Mac job, which ends green but tested nothing). A batch run's SHA is the one its name states, not the tip of master GitHub files it
# under. It may be older than
# the deployed SHA, and the hook must still be due there. No answer from GitHub, or no such SHA: nothing starts; after 48 h of that, one factory Issue.
# A due hook starts, at any hour, only when the automatic-release gate is open: the last release (the marker's mtime) is at least 24 h old, and a
# factory slot of the apple class is free: no Apple job runs and a test slot is open, so a release never runs next to another release or a lead's
# check. So a day of apple/** commits yields at most one automatic release per hook, and no commit starts one by itself. `make testflight` /
# `make mac-release` by hand never come through here.
# Overrides (tests): RELEASE_MIN_INTERVAL_SECS, FACTORY_BIN, APPLE_RUNS_BIN (prints the apple.yml runs JSON),
# APPLE_JOBS_BIN (prints the jobs JSON of the run id it gets).
# Each job caps xcodebuild at SWIFT_JOBS (default 2, the Makefile's and apple-proof's number).
# The marker is written only after the make target succeeded; a failure writes `<hook>-failed` and holds the hook off for an hour.
# Runs from the app clone, but every release builds in its own worktree (~/.iris/release-src/<hook>) at the exact SHA, so the poller's
# `git reset --hard` never moves sources under a running archive.
set -u

RELEASE_HOME="${RELEASE_HOME:-$HOME/.iris}"
APP_DIR="${APP_DIR:-$RELEASE_HOME/app}"
RELEASE_ENV="$RELEASE_HOME/release.env"
WEEK_SECS=604800
FAILED_HOLD_SECS=3600
MIN_INTERVAL_SECS="${RELEASE_MIN_INTERVAL_SECS:-86400}"
FACTORY_BIN="${FACTORY_BIN:-factory}"
APPLE_RUNS_BIN="${APPLE_RUNS_BIN:-apple_runs_request}"
APPLE_JOBS_BIN="${APPLE_JOBS_BIN:-apple_jobs_request}"
CI_REPO="jkrumm/iris"
NO_GREEN_ISSUE_SECS=172800
JOBS_CAP="${SWIFT_JOBS:-2}"
JOBS_STATE_DIR="${JOBS_STATE_DIR:-$HOME/.local/state/jobs}"
# scripts/apple-slot waits up to 30 min for the factory's Apple slot (other repos and workers share it); the build itself gets 40 min; jobrun's deadline covers both.
SLOT_WAIT_MS=1800000
BUILD_SECS=2400
# `factory slot run` (inside apple-slot) kills a command after its own 30 min run limit and answers rc 124, whatever BUILD_SECS says; a loaded host took 33 min
# for a Mac archive once. The slot's limit sits above the build's `timeout`, so `timeout` is the only deadline the build has.
SLOT_RUN_MS=$(( (BUILD_SECS + 300) * 1000 ))
JOB_DEADLINE_SECS=4800

# The poller's LaunchAgent has PATH=~/.local/bin:/opt/homebrew/bin:/usr/bin:/bin: no /usr/sbin (`spctl` in mac-release.sh) and no /sbin.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin:/usr/bin:/bin:$PATH"
JOBRUN_BIN="${JOBRUN_BIN:-jobrun}"
START_CONFIRM_SECS="${START_CONFIRM_SECS:-10}"

log() {
  print "[$(date '+%Y-%m-%dT%H:%M:%S%z')] release: $*"
}

# `NAME=1` in release.env; nothing else is read from it (never sourced).
switch_on() {
  [[ -f "$RELEASE_ENV" ]] && grep -qE "^$1=[\"']?1[\"']?[[:space:]]*\$" "$RELEASE_ENV"
}

hook_field() { # <hook> <field>
  case "$1:$2" in
    testflight:switch) print TESTFLIGHT ;;
    testflight:target) print "testflight UPLOAD=1" ;;
    testflight:marker) print "$RELEASE_HOME/testflight-sha" ;;
    mac:switch) print MAC_RELEASE ;;
    mac:target) print "mac-release IDENTITY=developer-id" ;;
    mac:marker) print "$RELEASE_HOME/mac-release-sha" ;;
  esac
}

file_age_secs() {
  local m
  # GNU stat first: its -f means "file system", so the BSD form would not fail cleanly there.
  m=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null) || return 1
  print $(( $(date +%s) - m ))
}

# True when <sha> holds a release-note fragment the marker's SHA does not (the same rule as scripts/check-fragment.sh). --no-renames: a pruned fragment replaced by a similar one counts as an addition.
has_new_fragment() { # <last> <sha>
  [[ -n "$(git -C "$APP_DIR" diff --no-renames --name-only --diff-filter=A "$1" "$2" -- '.changes/unreleased/*.yaml' 2>/dev/null)" ]]
}

# Why the hook should run now: prints a reason, or nothing. "skip: <why>" = apple/** changed but the hook is not due (the caller logs it once per SHA).
due_reason() { # <hook> <sha>
  local hook="$1" sha="$2" marker last age skip=''
  marker=$(hook_field "$hook" marker)
  last=$(cat "$marker" 2>/dev/null || print '')
  if [[ -z "$last" ]] || ! git -C "$APP_DIR" cat-file -e "${last}^{commit}" 2>/dev/null; then
    print "no usable marker: first release"
    return
  fi
  age=$(file_age_secs "$marker") || return
  if [[ "$last" != "$sha" ]] && [[ -n "$(git -C "$APP_DIR" diff --name-only "$last" "$sha" -- apple 2>/dev/null)" ]]; then
    if has_new_fragment "$last" "$sha"; then
      print "apple/** changed since ${last[1,12]} with a new release note"
      return
    fi
    if (( age > WEEK_SECS )); then
      print "apple/** changed since ${last[1,12]} without a release note, marker is $(( age / 86400 )) days old (weekly fallback)"
      return
    fi
    skip="apple/** changed since ${last[1,12]} but no release note is new; waits for one or for the marker to be 7 days old (now $(( age / 3600 )) h)"
  fi
  # The weekly rebuild is for TestFlight's 90-day expiry. A Mac release has none, and its tag (build = commit count) would already exist.
  if [[ "$hook" == testflight ]] && (( age > WEEK_SECS )); then
    print "marker is $(( age / 86400 )) days old (weekly rebuild)"
    return
  fi
  [[ -z "$skip" ]] || print "skip: $skip"
}

# Logs why a hook does not start, once per SHA and <kind> (a tick comes every 120 s). DRY_RUN always prints and records nothing.
log_once() { # <hook> <sha> <kind> <line>
  local seen="$RELEASE_HOME/$1-$3-logged"
  if [[ "${DRY_RUN:-}" != 1 ]]; then
    [[ "$(cat "$seen" 2>/dev/null)" == "$2" ]] && return
    mkdir -p "$RELEASE_HOME" && print -r -- "$2" > "$seen"
  fi
  log "$4"
}

# The automatic-release gate: prints why it is closed, or nothing when open.
gate_closed_reason() { # <hook>
  local marker age
  marker=$(hook_field "$1" marker)
  if age=$(file_age_secs "$marker") && (( age < MIN_INTERVAL_SECS )); then
    print "last release $(( age / 60 )) min ago (minimum $(( MIN_INTERVAL_SECS / 3600 )) h between automatic releases)"
    return
  fi
  if apple_slot_busy; then
    print "the Apple slot or the factory test slots are busy"
  fi
}

# True when no Apple slot is free right now: a lease of the apple class (the name ends -apple) for no wait (exit 75 = none within the wait),
# given back at once. No `factory` (or a server outage, which `slot run` answers by running the command) counts as free.
apple_slot_busy() {
  command -v "$FACTORY_BIN" >/dev/null 2>&1 || return 1
  FACTORY_SLOT_WAIT_MS=1 "$FACTORY_BIN" slot run --name iris-release-apple -- true >/dev/null 2>&1
  (( $? == 75 ))
}

# The last 100 completed apple.yml runs on master. Same token and limits as mini-deploy.sh's check-run request.
apple_runs_request() {
  github_actions_get "workflows/apple.yml/runs?branch=master&status=completed&per_page=100"
}

# The jobs of one run's latest attempt (their count, names and conclusions are read).
apple_jobs_request() { # <run id>
  github_actions_get "runs/$1/jobs?per_page=100"
}

github_actions_get() { # <path below actions/>
  local token
  token=$(secrets-run read op://mini/github/token 2>/dev/null)
  [[ -n "$token" ]] || return 1
  curl -fsS --max-time 10 \
    -H "Authorization: Bearer $token" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$CI_REPO/actions/$1"
}

# Fills APPLE_RUNS with "<tested sha> <event> <conclusion>" lines, newest run first, once per tick. A dropped run (cancelled, no job) and a green nightly whose check-apple did not pass are left out. APPLE_RUNS_STATE is "ok" or "unreadable".
# Called directly, never in $(...): the answer must outlive the call.
APPLE_RUNS=''
APPLE_RUNS_STATE=''
fetch_apple_runs() {
  [[ -z "$APPLE_RUNS_STATE" ]] || return 0
  APPLE_RUNS_STATE=unreadable
  local resp lines id sha event conclusion jobs count passed kept=''
  resp=$("$APPLE_RUNS_BIN") || return 0
  [[ -n "$resp" ]] || return 0  # jq reads an empty body as no error and no runs
  lines=$(print -r -- "$resp" | jq -r '
    if (.workflow_runs | type) != "array" then error("no workflow_runs") else . end
    | .workflow_runs | sort_by(.created_at) | reverse[]
    # Only a dispatch title is read. One that names anything but a whole commit id tested an unknown commit: the run proves nothing.
    | (if .event == "workflow_dispatch" then .display_title // "" else "" end) as $title
    | if $title | startswith("CI full run of ") | not then .tested = .head_sha
      else .tested = ($title | capture("^CI full run of (?<sha>[0-9a-f]{40})$").sha) end
    | "\(.id) \(.tested) \(.event) \(.conclusion)"
  ') || return 0
  while read -r id sha event conclusion; do
    if [[ "$conclusion" == cancelled ]]; then
      jobs=$("$APPLE_JOBS_BIN" "$id") || return 0
      count=$(print -r -- "$jobs" | jq -er '.total_count | numbers') || return 0
      (( count > 0 )) || continue
    elif [[ "$event" == schedule && "$conclusion" == success ]]; then
      jobs=$("$APPLE_JOBS_BIN" "$id") || return 0
      passed=$(print -r -- "$jobs" | jq -er '[.jobs[] | select(.name == "check-apple" and .conclusion == "success")] | length') || return 0
      (( passed > 0 )) || continue
    fi
    kept+="$sha $event $conclusion"$'\n'
  done <<< "$lines"
  APPLE_RUNS="$kept"
  APPLE_RUNS_STATE=ok
}

is_ancestor() { # <ancestor> <sha>
  git -C "$APP_DIR" merge-base --is-ancestor "$1" "$2" 2>/dev/null
}

# True when a successful full run is on <sha> or an ancestor, and every red run that <sha> contains is contained in that full run's SHA.
# Reads green_sha's `full` and `red`.
covered_by_full_run() { # <sha>
  local base bad
  for base in $full; do
    is_ancestor "$base" "$1" || continue
    for bad in $red; do
      if is_ancestor "$bad" "$1" && ! is_ancestor "$bad" "$base"; then continue 2; fi
    done
    return 0
  done
  return 1
}

# The newest SHA up to <deployed> that may be released (the header's rule), or nothing. Needs fetch_apple_runs. <marker> empty: no lower bound.
green_sha() { # <marker> <deployed>
  local marker="$1" deployed="$2" run_sha event conclusion candidate
  local -A newest
  local -a full red
  while read -r run_sha event conclusion; do
    [[ -n "$run_sha" && -z "${newest[$run_sha]:-}" ]] || continue  # per SHA only the newest run counts
    newest[$run_sha]="$conclusion"
    if [[ "$conclusion" != success ]]; then
      red+=("$run_sha")
    elif [[ "$event" == (schedule|workflow_dispatch) ]]; then
      full+=("$run_sha")
    fi
  done <<< "$APPLE_RUNS"
  for candidate in $(git -C "$APP_DIR" rev-list --topo-order "$deployed"); do
    [[ "${newest[$candidate]:-}" == success ]] || continue
    [[ -z "$marker" ]] || is_ancestor "$marker" "$candidate" || continue
    covered_by_full_run "$candidate" || continue
    print "$candidate"
    return
  done
}

# A hook that is due but has had no green SHA for 48 h: one factory Issue per hook and marker. DRY_RUN writes and files nothing.
no_green_apple_run() { # <hook> <sha> <marker sha> <why>
  local hook="$1" sha="$2" last="$3" why="$4" since="$RELEASE_HOME/$1-no-green-since" filed="$RELEASE_HOME/$1-no-green-filed" age key facts
  log_once "$hook" "$sha" no-green "$hook due but no green Apple run at ${sha[1,12]}: $why"
  [[ "${DRY_RUN:-}" != 1 ]] || return 0
  mkdir -p "$RELEASE_HOME"
  [[ -f "$since" ]] || : > "$since"
  age=$(file_age_secs "$since") && (( age >= NO_GREEN_ISSUE_SECS )) || return 0
  key="iris-no-green-apple-$hook-${${last[1,12]}:-none}"
  [[ "$(cat "$filed" 2>/dev/null)" != "$key" ]] || return 0
  facts=$(jq -n --arg hook "$hook" --arg sha "${sha[1,12]}" --arg last "${${last[1,12]}:-none}" --arg why "$why" '{
    why: "The \($hook) release has been due for 48 hours and no commit has green Apple tests, so nothing ships.",
    what: "scripts/release-hooks.sh on the mini: deployed \($sha), last release \($last). Last reason: \($why).",
    change: "Find why apple.yml is not green on master (gh run list --workflow apple.yml --branch master), fix it, then run it by hand (workflow_dispatch) on master.",
    acceptance: "A full apple.yml run is green on master and the release hook starts."
  }')
  if print -r -- "$facts" | "$FACTORY_BIN" issue new --repo iris --title "The $hook release waits for green Apple tests" --facts - --key "$key" --alone; then
    print -r -- "$key" > "$filed"
    log "$hook: filed a factory Issue ($key)"
  else
    log "$hook: could not file the factory Issue ($key), retries next tick"
  fi
}

# Starts the job in a session of its own and returns only once it is in that session. The poller's jobrun SIGKILLs the process group of the
# script it ran as soon as the script exits; a child that had not yet called setsid (a bare `perl ... &` and an immediate exit loses that
# race every time) died with it, which is why a due hook logged "starting detached" and nothing ever ran. Here perl forks, the child
# setsid()s and signals over a pipe, the foreground parent waits for that byte: no code path leaves the child in the script's group.
# Output goes to the log file so the poller's pipes close at once. <token> is echoed by the job into the log as its first line.
start_detached() { # <hook> <sha> <token>
  local hook="$1" sha="$2" token="$3" logfile="$HOME/Library/Logs/iris-release-$1.log"
  mkdir -p "${logfile:h}"
  perl -MPOSIX -e '
    pipe(R, W) or die "pipe: $!";
    defined(my $pid = fork) or die "fork: $!";
    if ($pid) { close W; my $ok = ""; read(R, $ok, 1); exit($ok eq "1" ? 0 : 1) }
    close R;
    unless (defined POSIX::setsid()) { syswrite(W, "0"); die "setsid: $!" }
    syswrite(W, "1"); close W;
    exec @ARGV or die "exec: $!";
  ' -- \
    zsh -c '
      print "[$(date "+%Y-%m-%dT%H:%M:%S%z")] release: $1: detached job started (pid $$, token $5)"
      "$6" "com.jkrumm.iris-release-$1" --owner iris --timeout "$2" --lock "iris-release-$1" -- "$3/scripts/release-hooks.sh" --run "$1" "$4"
      rc=$?
      exit $rc
    ' release-hooks "$hook" "$JOB_DEADLINE_SECS" "$APP_DIR" "$sha" "$token" "$JOBRUN_BIN" </dev/null >>"$logfile" 2>&1
}

# True once the detached job has written its first line (<token>) into the hook's log, within START_CONFIRM_SECS.
job_confirmed() { # <hook> <token>
  local logfile="$HOME/Library/Logs/iris-release-$1.log" i
  for (( i = 0; i < START_CONFIRM_SECS * 5; i++ )); do
    grep -qF "token $2)" "$logfile" 2>/dev/null && return 0
    sleep 0.2
  done
  return 1
}

decide() { # <sha>
  local sha="$1" hook sw reason failed_age target gated token since marker last release
  for hook in testflight mac; do
    sw=$(hook_field "$hook" switch)
    since="$RELEASE_HOME/$hook-no-green-since"
    if ! switch_on "$sw"; then
      log "$hook skipped: $sw=1 not set in $RELEASE_ENV"
      continue
    fi
    target=$(hook_field "$hook" target)
    if [[ "$hook" == mac ]] && ! make -C "$APP_DIR" -n mac-release >/dev/null 2>&1; then
      log "$hook skipped: the Makefile has no mac-release target yet"
      continue
    fi
    reason=$(due_reason "$hook" "$sha")
    if [[ -z "$reason" || "$reason" == skip:* ]]; then
      [[ "${DRY_RUN:-}" == 1 ]] || rm -f "$since"  # nothing is due: the 48 h start over
    fi
    [[ -n "$reason" ]] || continue
    if [[ "$reason" == skip:* ]]; then
      log_once "$hook" "$sha" skip "$hook not due at ${sha[1,12]}: ${reason#skip: }"
      continue
    fi
    if failed_age=$(file_age_secs "$RELEASE_HOME/$hook-failed") && (( failed_age < FAILED_HOLD_SECS )); then
      log "$hook held off: it failed $(( failed_age / 60 )) min ago (retries after $(( FAILED_HOLD_SECS / 60 )) min)"
      continue
    fi
    if gated=$(gate_closed_reason "$hook") && [[ -n "$gated" ]]; then
      log_once "$hook" "$sha" waiting "$hook due ($reason) but waiting: $gated"
      continue
    fi
    marker=$(hook_field "$hook" marker)
    last=$(cat "$marker" 2>/dev/null || print '')
    [[ -n "$last" ]] && git -C "$APP_DIR" cat-file -e "${last}^{commit}" 2>/dev/null || last=''
    fetch_apple_runs
    if [[ "$APPLE_RUNS_STATE" != ok ]]; then
      no_green_apple_run "$hook" "$sha" "$last" "no readable answer from GitHub about apple.yml"
      continue
    fi
    release=$(green_sha "$last" "$sha")
    if [[ -z "$release" ]]; then
      no_green_apple_run "$hook" "$sha" "$last" "no commit since the last release has green Apple tests"
      continue
    fi
    reason=$(due_reason "$hook" "$release")
    if [[ -z "$reason" || "$reason" == skip:* ]]; then
      no_green_apple_run "$hook" "$sha" "$last" "the newest green commit ${release[1,12]} has nothing to release"
      continue
    fi
    if [[ "${DRY_RUN:-}" == 1 ]]; then
      log "$hook DRY_RUN would start: make $target at ${release[1,12]} ($reason); scripts/apple-slot, nice -n 10, detached jobrun com.jkrumm.iris-release-$hook"
      continue
    fi
    rm -f "$since"
    token="$(date +%s)-$$-$hook"
    log "$hook starting: make $target at ${release[1,12]} ($reason); output in ~/Library/Logs/iris-release-$hook.log"
    if ! start_detached "$hook" "$release" "$token"; then
      log "$hook NOT started: the detached session could not be set up (see ~/Library/Logs/iris-release-$hook.log)"
    elif job_confirmed "$hook" "$token"; then
      log "$hook detached job started (confirmed in its log)"
    else
      log "$hook NOT confirmed: no line from the detached job in ~/Library/Logs/iris-release-$hook.log within ${START_CONFIRM_SECS} s"
    fi
  done
}

# The detached job (under jobrun, which holds iris-release-<hook>): a worktree at the SHA, the Apple slot, the make target, the marker.
run_hook() { # <hook> <sha>
  local hook="$1" sha="$2" marker tree target rc
  marker=$(hook_field "$hook" marker)
  target=$(hook_field "$hook" target)
  tree="$RELEASE_HOME/release-src/$hook"
  log "$hook: release tree $tree at ${sha[1,12]}"
  mkdir -p "${tree:h}"
  if [[ -d "$tree" ]]; then
    git -C "$tree" checkout --quiet --detach "$sha" || { log "$hook: checkout failed"; return 1; }
  else
    git -C "$APP_DIR" worktree prune
    git -C "$APP_DIR" worktree add --quiet --detach "$tree" "$sha" || { log "$hook: worktree add failed"; return 1; }
  fi
  log "$hook: make $target (apple-slot, nice 10, xcodebuild -jobs $JOBS_CAP)"
  # shellcheck disable=SC2086  # $target is "testflight UPLOAD=1": two words on purpose
  (cd "$tree" && SWIFT_JOBS="$JOBS_CAP" FACTORY_SLOT_WAIT_MS="$SLOT_WAIT_MS" FACTORY_SLOT_RUN_MS="$SLOT_RUN_MS" IRIS_APPLE_STEP="release-$hook" scripts/apple-slot nice -n 10 timeout "$BUILD_SECS" make ${=target})
  rc=$?
  if (( rc != 0 )); then
    log "$hook: FAILED rc=$rc — held off for $(( FAILED_HOLD_SECS / 60 )) min"
    print -r -- "$sha" > "$RELEASE_HOME/$hook-failed"
    return $rc
  fi
  rm -f "$RELEASE_HOME/$hook-failed"
  print -r -- "$sha" > "$marker.tmp.$$" && mv -f "$marker.tmp.$$" "$marker"
  log "$hook: released ${sha[1,12]}, marker written"
}

main() {
  if [[ "${1:-}" == "--run" ]]; then
    run_hook "${2:?hook}" "${3:?sha}"
    return
  fi
  local sha="${1:?usage: release-hooks.sh <sha> | --run <hook> <sha>}"
  decide "$sha"
}

main "$@"
