#!/bin/zsh
# iris/scripts/release-hooks.sh — the poller's release hooks (Wave 22). `mini-deploy.sh` runs `release-hooks.sh <sha>` on every tick whose
# master SHA is deployed (CI-green gated there); this starts at most one detached release per hook, never inline: the poller's own jobrun
# deadline is 1800 s and it must stay fast.
#
#   release-hooks.sh <sha>                    decide per hook, start detached jobs (DRY_RUN=1: print what would start, change nothing)
#   release-hooks.sh --run <hook> <sha>       the detached job itself: release tree at <sha>, Apple lock, make target, marker on success
#
# Hooks (name, switch in ~/.iris/release.env, make target, marker):
#   testflight  TESTFLIGHT=1   `make testflight UPLOAD=1`   ~/.iris/testflight-sha
#   mac         MAC_RELEASE=1  `make mac-release IDENTITY=developer-id`  ~/.iris/mac-release-sha   (only when the Makefile has the target)
# `~/.iris/release.env` is untracked and holds only those switches; absent or a switch not `1` = hook off (logged as skipped, once per tick).
# A hook is DUE when apple/** changed since its marker's SHA AND the SHA holds a release-note fragment (.changes/unreleased/*.yaml) the marker's SHA does
# not: a bump or a test change has nothing to tell and starts no build. Fallback for both hooks: apple/** changed without a new fragment and the marker is
# older than 7 days, so a dependency or security fix still ships. TestFlight also rebuilds weekly without any change (builds expire after 90 days); a Mac
# release with no apple/** change is never due. A tick that skips for lack of a fragment logs why once per SHA (<hook>-skip-logged in RELEASE_HOME).
# A due hook starts, at any hour, only when the automatic-release gate is open: the last release (the marker's mtime) is at least 12 h old, the Apple lock
# is free, and a factory test slot is free (so a release never runs next to another release or a lead's check). So a day of apple/** commits yields at
# most one automatic release per hook, and no commit starts one by itself. `make testflight` / `make mac-release` by hand never come through here.
# Overrides (tests): RELEASE_MIN_INTERVAL_SECS, APPLE_LOCK, FACTORY_BIN.
# Each job caps xcodebuild at SWIFT_JOBS (default 2, the Makefile's and apple-proof's number) and samples its process tree's resident memory; the peak
# lands in the job state as `peak_rss_mb` (jobrun rewrites its state file when the command ends, so the wrapper merges the number in afterwards).
# The marker is written only after the make target succeeded; a failure writes `<hook>-failed` and holds the hook off for an hour.
# Runs from the app clone, but every release builds in its own worktree (~/.iris/release-src/<hook>) at the exact SHA, so the poller's
# `git reset --hard` never moves sources under a running archive.
set -u

RELEASE_HOME="${RELEASE_HOME:-$HOME/.iris}"
APP_DIR="${APP_DIR:-$RELEASE_HOME/app}"
RELEASE_ENV="$RELEASE_HOME/release.env"
WEEK_SECS=604800
FAILED_HOLD_SECS=3600
MIN_INTERVAL_SECS="${RELEASE_MIN_INTERVAL_SECS:-43200}"
FACTORY_BIN="${FACTORY_BIN:-factory}"
APPLE_LOCK="${APPLE_LOCK:-/tmp/iris-apple.lock}"
JOBS_CAP="${SWIFT_JOBS:-2}"
SAMPLE_SECS=5
JOBS_STATE_DIR="${JOBS_STATE_DIR:-$HOME/.local/state/jobs}"
# scripts/apple-slot waits up to 30 min for the Apple lock and the factory test slot (other workers share them); the build itself gets 40 min; jobrun's deadline covers both.
LOCK_WAIT_SECS=1800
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
  m=$(stat -f %m "$1" 2>/dev/null) || return 1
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

# Logs why a hook is not due, once per SHA (a tick comes every 120 s). DRY_RUN always prints and records nothing.
note_skip() { # <hook> <sha> <why>
  local seen="$RELEASE_HOME/$1-skip-logged"
  if [[ "${DRY_RUN:-}" != 1 ]]; then
    [[ "$(cat "$seen" 2>/dev/null)" == "$2" ]] && return
    mkdir -p "$RELEASE_HOME" && print -r -- "$2" > "$seen"
  fi
  log "$1 not due at ${2[1,12]}: $3"
}

# The automatic-release gate: prints why it is closed, or nothing when open.
gate_closed_reason() { # <hook>
  local marker age
  marker=$(hook_field "$1" marker)
  if age=$(file_age_secs "$marker") && (( age < MIN_INTERVAL_SECS )); then
    print "last release $(( age / 60 )) min ago (minimum $(( MIN_INTERVAL_SECS / 3600 )) h between automatic releases)"
    return
  fi
  if command -v lockf >/dev/null 2>&1 && ! lockf -t 0 "$APPLE_LOCK" true 2>/dev/null; then
    print "the Apple lock is held"
    return
  fi
  if test_slot_busy; then
    print "the factory test slots are busy"
  fi
}

# True when no factory test slot is free right now: a lease on one for no wait (exit 75 = none within the wait), given back at once.
# No `factory` (or a server outage, which `slot run` answers by running the command) counts as free.
test_slot_busy() {
  command -v "$FACTORY_BIN" >/dev/null 2>&1 || return 1
  FACTORY_SLOT_WAIT_MS=1 "$FACTORY_BIN" slot run --name iris-release-gate -- true >/dev/null 2>&1
  (( $? == 75 ))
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
      began=$(date +%s)
      "$6" "com.jkrumm.iris-release-$1" --owner iris --timeout "$2" --lock "iris-release-$1" -- "$3/scripts/release-hooks.sh" --run "$1" "$4"
      rc=$?
      "$3/scripts/release-hooks.sh" --record-peak "$1" "$began"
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
  local sha="$1" hook sw reason failed_age target gated token
  for hook in testflight mac; do
    sw=$(hook_field "$hook" switch)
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
    [[ -n "$reason" ]] || continue
    if [[ "$reason" == skip:* ]]; then
      note_skip "$hook" "$sha" "${reason#skip: }"
      continue
    fi
    if failed_age=$(file_age_secs "$RELEASE_HOME/$hook-failed") && (( failed_age < FAILED_HOLD_SECS )); then
      log "$hook held off: it failed $(( failed_age / 60 )) min ago (retries after $(( FAILED_HOLD_SECS / 60 )) min)"
      continue
    fi
    if gated=$(gate_closed_reason "$hook") && [[ -n "$gated" ]]; then
      log "$hook due ($reason) but waiting: $gated"
      continue
    fi
    if [[ "${DRY_RUN:-}" == 1 ]]; then
      log "$hook DRY_RUN would start: make $target at ${sha[1,12]} ($reason); scripts/apple-slot, nice -n 10, detached jobrun com.jkrumm.iris-release-$hook"
      continue
    fi
    token="$(date +%s)-$$-$hook"
    log "$hook starting: make $target at ${sha[1,12]} ($reason); output in ~/Library/Logs/iris-release-$hook.log"
    if ! start_detached "$hook" "$sha" "$token"; then
      log "$hook NOT started: the detached session could not be set up (see ~/Library/Logs/iris-release-$hook.log)"
    elif job_confirmed "$hook" "$token"; then
      log "$hook detached job started (confirmed in its log)"
    else
      log "$hook NOT confirmed: no line from the detached job in ~/Library/Logs/iris-release-$hook.log within ${START_CONFIRM_SECS} s"
    fi
  done
}

# Peak resident memory (KB, summed over the process tree below <root pid>) sampled every SAMPLE_SECS into <file>. RSS counts shared pages once per process,
# so this is an upper bound of the build's footprint, which is the safe direction for a budget.
sample_peak() { # <root pid> <file>
  local peak=0 now
  while true; do
    now=$(ps -axo pid=,ppid=,rss= | awk -v root="$1" '{ rss[$1]=$3; par[$1]=$2 } END { for (p in par) { q=p; while (q != "" && q != 0 && q != root) q=par[q]; if (q == root) s+=rss[p] } print s+0 }')
    (( now > peak )) && peak=$now && print -r -- "$peak" > "$2"
    sleep "$SAMPLE_SECS"
  done
}

# After jobrun ended (it rewrites the state file from scratch): add the peak to this run's state, only when jobrun really ran in this wrapper (a lock-held skip
# leaves the old state, and the running job's peak file alone).
record_peak() { # <hook> <wrapper start epoch>
  local hook="$1" began="$2" file state tmp kb
  file="$RELEASE_HOME/peak-$hook.kb"
  state="$JOBS_STATE_DIR/com.jkrumm.iris-release-$hook.json"
  [[ -f "$file" && -f "$state" ]] || return 0
  kb=$(cat "$file")
  tmp="$state.peak.$$"
  jq -e --argjson kb "${kb:-0}" --argjson began "$began" \
    'select((.started | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) >= $began) | .peak_rss_mb = (($kb / 1024) | floor) | .peak_rss_run_id = .run_id' \
    "$state" > "$tmp" && mv -f "$tmp" "$state" && rm -f "$file" || rm -f "$tmp"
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
  rm -f "$RELEASE_HOME/peak-$hook.kb"
  sample_peak $$ "$RELEASE_HOME/peak-$hook.kb" &
  local sampler=$!
  # shellcheck disable=SC2086  # $target is "testflight UPLOAD=1": two words on purpose
  (cd "$tree" && SWIFT_JOBS="$JOBS_CAP" APPLE_LOCK_WAIT="$LOCK_WAIT_SECS" FACTORY_SLOT_RUN_MS="$SLOT_RUN_MS" scripts/apple-slot nice -n 10 timeout "$BUILD_SECS" make ${=target})
  rc=$?
  kill "$sampler" 2>/dev/null
  log "$hook: peak memory $(( $(cat "$RELEASE_HOME/peak-$hook.kb" 2>/dev/null || print 0) / 1024 )) MB (process-tree RSS)"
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
  if [[ "${1:-}" == "--record-peak" ]]; then
    record_peak "${2:?hook}" "${3:?wrapper start epoch}"
    return
  fi
  local sha="${1:?usage: release-hooks.sh <sha> | --run <hook> <sha>}"
  decide "$sha"
}

main "$@"
