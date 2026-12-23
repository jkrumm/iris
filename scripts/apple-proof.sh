#!/usr/bin/env bash
# apple-proof.sh — one verifier run that proves an Apple change on the mini: iOS in the pinned simulator, then the Mac app.
#
# Run it through `make proof-apple` (the Makefile wraps it in scripts/apple-slot --sim: one Apple job at a time, every simulator
# shut down when it ends). Starting from a clean state, it:
#   1. shuts every simulator down, erases the pinned one (refuses to start while an IrisMac is already running)
#   2. iOS: builds Iris, installs, launches with -IrisFakeCapture, writes the screenshot and the UI element tree
#   3. Mac: builds IrisMac, launches it with -IrisFakeData -IrisMacPanelWindow -IrisMacSnapshot <dir> (the app renders its own windows
#      to PNG and quits; the mini has no Screen Recording grant, so screencapture cannot see it)
#   4. shuts every simulator down and prints the artifacts, the simulator state and the load (start, peak, end)
#
# Output: .artifacts/proof/<time>/{ios/,mac/,mac-de/,contact-*.png,proof.txt} (mac/ English, mac-de/ German; the iPhone tour is German). Exit 0 only when the iOS
# screenshot and every expected Mac PNG exist, no picture is of one colour or byte-identical to another of its directory
# (scripts/proof-pictures.ts: a file that exists proves nothing), and no simulator is left booted. One contact sheet per device
# (contact-ios.png, contact-mac.png, contact-mac-de.png, ImageMagick) shows every screen at once; a reader still looks at each picture.
# This proves "it builds, launches and looks right"; the test suites stay CI's.
# Env: SIM_NAME / SIM_OS (the pinned simulator in apple/Makefile.mk), IOS_ARGS (extra launch arguments for Iris), PROOF_MAC=0 / PROOF_IOS=0
# (skip a half), UI_SETTLE (seconds before the UI tree, default 8), MAC_TIMEOUT (seconds for the Mac snapshot run, default 240).
set -uo pipefail
cd "$(dirname "$0")/.."

SIM_NAME=${SIM_NAME:-iPhone 17}
SIM_OS=${SIM_OS:-27.0}
UI_SETTLE=${UI_SETTLE:-8}
MAC_TIMEOUT=${MAC_TIMEOUT:-240}
APP_BUNDLE=com.jkrumm.iris
DD=apple/.dd.noindex
# Capped like apple/Makefile.mk's test runners: 2 build jobs (an uncapped cold build of both schemes peaked at a 1-minute load of 408 on 12 cores), low priority.
XCB=(nice -n 10 xcodebuild -packageAuthorizationProvider netrc -project apple/Iris.xcodeproj -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO -jobs "${SWIFT_JOBS:-2}"
  IDEBuildOperationMaxNumberOfConcurrentCompileTasks="${SWIFT_JOBS:-2}" SWIFT_COMPILATION_MODE=incremental)
# The local stall watch, as in apple/Makefile.mk.
[[ -n "${CI:-}" ]] || XCB=(scripts/xcb-retry --watch "${XCB[@]}")
MAC_EXPECTED=(menu menu-dark menu-ask window-all window-all-dark window-shell window-shell-dark speaker-menu window-thread window-chat-mermaid window-details window-details-dark window-details-longest window-details-longest-dark window-details-failed window-delete-dialog window-details-thread window-running window-steps window-streaming window-filtered window-new window-composer window-sent tooltip-icon tooltip-icon-dark tooltip-disabled tooltip-disabled-dark tooltip-shortcut tooltip-shortcut-dark tooltip-long-de tooltip-long-de-dark
  window-answered window-transcript settings-connection settings-connection-dark settings-recording settings-general settings-general-update window-unreachable window-update sidebar-connected sidebar-unreachable onboarding recording recording-refused artifact-island artifact-island-dark
  window-toolbar-transcribe window-toolbar-transcribe-dark window-toolbar-stop window-toolbar-stop-dark window-filter window-filter-dark window-filter-active
  window-library-chats window-library-chats-dark window-library-transcripts window-library-transcripts-dark window-library-all window-library-all-dark
  window-library-favorites window-library-favorites-dark window-library-archive window-library-archive-dark
  artifact-cards artifact-cards-dark artifact-viewer artifact-viewer-dark)

out=.artifacts/proof/$(date +%Y%m%d-%H%M%S)
mkdir -p "$out/ios" "$out/mac" "$out/mac-de"
report="$out/proof.txt"
failures=0

say() { echo "$*" | tee -a "$report"; }
fail() { say "FAIL: $*"; failures=$((failures + 1)); }
load1() { sysctl -n vm.loadavg | awk '{print $2}'; }

# A sampler records "<phase> <1-minute load>" every 5 s. The load is host-wide: other jobs on the mini count too, so the report shows
# the start and end value next to the per-phase peak (a peak far above both is this run's).
loadlog=$(mktemp)
phasefile=$(mktemp)
phase() { echo "$1" >"$phasefile"; }
phase start
(while :; do echo "$(cat "$phasefile") $(load1)" >>"$loadlog"; sleep 5; done) &
sampler=$!
cleanup() {
  kill "$sampler" 2>/dev/null
  xcrun simctl shutdown all >/dev/null 2>&1 || true
  rm -f "$loadlog" "$phasefile"
}
trap cleanup EXIT
trap 'exit 143' TERM HUP INT

say "proof-apple $(date -u +%FT%TZ) sha=$(git rev-parse --short HEAD) load_start=$(load1)"

# --- 1. clean state
xcrun simctl shutdown all >/dev/null 2>&1 || true
if [[ "${PROOF_MAC:-1}" != 0 ]] && pgrep -x IrisMac >/dev/null; then
  echo "an IrisMac is already running; quit it first (the snapshot run would collide with it)" >&2
  exit 1
fi
udid=$(xcrun simctl list devices available -j | jq -r --arg rt "com.apple.CoreSimulator.SimRuntime.iOS-${SIM_OS//./-}" --arg n "$SIM_NAME" \
  '.devices[$rt] // [] | map(select(.name == $n)) | first | .udid // empty')

# What to do when the pinned simulator is missing: the restore command is the one apple/Makefile.mk names (SIM_OS substituted).
runtime_hint() {
  local runtime="com.apple.CoreSimulator.SimRuntime.iOS-${SIM_OS//./-}" restore
  if xcrun simctl list runtimes available -j 2>/dev/null | jq -e --arg rt "$runtime" '.runtimes | any(.identifier == $rt)' >/dev/null; then
    say "  the runtime iOS $SIM_OS is installed, the device is not: xcrun simctl create '$SIM_NAME' '$SIM_NAME' $runtime"
    return
  fi
  restore=$(sed -n 's/.*`\(xcodebuild -downloadPlatform[^`]*\)`.*/\1/p' apple/Makefile.mk | head -n 1)
  restore=${restore:-"xcodebuild -downloadPlatform iOS -buildVersion $SIM_OS -exportPath <empty dir> -architectureVariant arm64"}
  say "  the runtime iOS $SIM_OS is not installed. Restore it (about 8 GB), then delete the export dir:"
  say "    ${restore//27.0/$SIM_OS}"
}

# The artifact island spike (WebView islands in the demo screen): light and dark screenshots, then the WebKit memory for 1, 5 and
# 10 islands. The screenshots count; the memory file is fail-soft (it says why when it could not measure).
mb_of() { # <pid>: "<MB> footprint|rss" (footprint where the system lets us read it, else resident size)
  local value
  value=$(footprint -p "$1" 2>/dev/null | awk '/Footprint:/ { v = $2; if ($3 == "KB") v /= 1024; else if ($3 == "GB") v *= 1024; printf "%.1f", v; exit }')
  # A simulator process reads 0 (no dirty-page accounting for it): that is not a measurement, fall back to the resident size.
  [[ -n "$value" && "$value" != "0.0" ]] && { echo "$value footprint"; return; }
  ps -o rss= -p "$1" 2>/dev/null | awk '{ printf "%.1f rss\n", $1 / 1024 }'
}
# The simulator's WebContent processes are host processes (the simulator runtime's WebKit): the ones that appear after the app
# launches, since the baseline, are the app's. No IrisMac runs here (checked above), other apps' WebContent stays in the baseline.
sim_webcontent_pids() { pgrep -f 'com.apple.WebKit.WebContent' | sort -u; }
# The sample reply's artifact cards and the viewer on the sample document (`-IrisArtifactSample cards|viewer`), light and dark.
artifact_screens() {
  local screen appearance
  for screen in cards viewer; do
    for appearance in light dark; do
      xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
      xcrun simctl ui "$udid" appearance "$appearance" >/dev/null 2>&1 || true
      xcrun simctl launch "$udid" "$APP_BUNDLE" -IrisArtifactSample "$screen" -IrisFakeCapture -AppleLanguages "(en)" -AppleLocale en_US >>"$out/ios/artifact-launch.txt" 2>&1 || true
      sleep 16
      xcrun simctl io "$udid" screenshot "$out/ios/artifact-$screen-$appearance.png" >/dev/null 2>&1
    done
  done
  xcrun simctl ui "$udid" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
}
artifact_spike() {
  local spike=(-IrisArtifactSpike -IrisFakeCapture -AppleLanguages "(en)" -AppleLocale en_US)
  xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl ui "$udid" appearance light >/dev/null 2>&1 || true
  xcrun simctl launch "$udid" "$APP_BUNDLE" "${spike[@]}" >"$out/ios/artifact-launch.txt" 2>&1 || true
  sleep 16
  xcrun simctl io "$udid" screenshot "$out/ios/artifact-light.png" >/dev/null 2>&1
  xcrun simctl ui "$udid" appearance dark >/dev/null 2>&1 || true
  xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch "$udid" "$APP_BUNDLE" "${spike[@]}" >>"$out/ios/artifact-launch.txt" 2>&1 || true
  sleep 16
  xcrun simctl io "$udid" screenshot "$out/ios/artifact-dark.png" >/dev/null 2>&1
  xcrun simctl ui "$udid" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true

  local memory="$out/ios/artifact-memory.txt"
  if ! command -v footprint >/dev/null 2>&1 && ! command -v ps >/dev/null 2>&1; then
    echo "not measured: neither footprint nor ps found" >"$memory"
    return
  fi
  local baseline n pid app_pid line pids count total app unit
  baseline=$(sim_webcontent_pids)
  echo "baseline webcontent_pids=$(echo "$baseline" | grep -c .)" >"$memory"
  for n in 1 5 10; do
    xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
    sleep 1
    app_pid=$(xcrun simctl launch "$udid" "$APP_BUNDLE" -IrisArtifactSpike -IrisArtifactIslands "$n" -IrisFakeCapture -AppleLanguages "(en)" -AppleLocale en_US 2>&1 | awk -F': ' '/:/ { print $NF; exit }')
    sleep 16
    pids=$(comm -13 <(echo "$baseline") <(sim_webcontent_pids))
    count=0 total=0
    for pid in $pids; do
      line=$(mb_of "$pid")
      [[ -n "$line" ]] || continue
      count=$((count + 1))
      total=$(awk -v a="$total" -v b="${line%% *}" 'BEGIN { printf "%.1f", a + b }')
      unit=${line##* }
    done
    app=$(mb_of "${app_pid:-0}")
    if ((count == 0)); then
      echo "islands=$n not measured: no new WebContent process appeared on the host (pgrep -f com.apple.WebKit.WebContent)" >>"$memory"
    else
      echo "islands=$n webcontent_processes=$count webcontent_footprint_mb=$total webcontent_source=$unit app_footprint_mb=${app%% *}" >>"$memory"
    fi
  done
  xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
}

# The screen tour, in German like the owner's phone: every tab, History in its three scopes, the recording screen, the composer with
# its keyboard, the filter sheet, Agents and Settings scrolled to their end, and the pushed screens of the sample data, light and
# dark, one launch each. `-IrisStartTab` picks the tab, `-IrisHistoryScope` History's switch, `-IrisOpen take|composer|filters` a screen
# over History, `-IrisOpenURL iris://memo/<id>` pushes a conversation or a memo's detail (fakes only). `@scroll` swipes the screen up
# until it ends (scripts/mbm; the UI tree is kept beside the picture).
IOS_TOUR=(
  "history-all:-IrisHistoryScope all"
  "history-chats:-IrisHistoryScope chats"
  "history-transcripts:-IrisHistoryScope transcripts"
  "agents:-IrisStartTab agents"
  "agents-end:-IrisStartTab agents @scroll"
  "agents-empty:-IrisStartTab agents -IrisFakeNoAgents"
  "settings:-IrisStartTab settings"
  "settings-end:-IrisStartTab settings @scroll"
  "recording:-IrisOpen take"
  "composer:-IrisOpen composer"
  "filters:-IrisOpen filters"
  "chat:-IrisOpenURL iris://memo/c1a0b7d2-4e61-4f38-9a15-3d8e6b2f7c40"
  "hermes:-IrisOpenURL iris://memo/d2b1c8e3-5f72-4a49-8b26-4e9f7c3a8d51"
  "transcript:-IrisOpenURL iris://memo/e8b3d2f0-4a17-4c59-8d60-1b7f3a9e5c24"
  "note:-IrisOpenURL iris://memo/a9d2e6c4-1f38-4b70-9c85-2e4a7d0b3f61"
)
# Swipes the open screen up until it ends: four long swipes within its first scroll view. A swipe drops the UI snapshot its refs belong
# to, so each one reads the tree again; every tree and answer is kept in the file.
scroll_to_end() { # <udid> <file>
  local snapshot ref swipe
  : >"$2"
  for swipe in 1 2 3 4; do
    ref=""
    for _ in 1 2 3; do
      snapshot=$(scripts/mbm ui-automation snapshot-ui --simulator-id "$1" 2>&1)
      echo "$snapshot" >>"$2"
      ref=$(awk -F'|' '/^Scroll \(/ { on = 1; next } on && $2 == "swipe" && $3 == "scroll-view" { gsub(/ /, "", $1); print $1; exit }' <<<"$snapshot")
      [[ -n "$ref" ]] && break
      sleep 3
    done
    [[ -n "$ref" ]] || return 1
    scripts/mbm ui-automation swipe --simulator-id "$1" --within-element-ref "$ref" --direction up --distance 0.9 --post-delay 1 >>"$2" 2>&1 || return 1
  done
}
# The simulator is still booted (the host's memory pressure can shut it down mid-run: every later step would wait out its sleep for nothing).
sim_is_up() { xcrun simctl list devices booted | grep -q "$udid"; }
ios_tour() {
  local entry name args appearance
  mkdir -p "$out/ios/tour"
  # The keyboard's first-use tip (swipe typing, "Continue") would cover the composer's first picture.
  xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true >/dev/null 2>&1 || true
  xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences KeyboardContinuousPathEnabled -bool false >/dev/null 2>&1 || true
  for appearance in light dark; do
    xcrun simctl ui "$udid" appearance "$appearance" >/dev/null 2>&1 || true
    for entry in "${IOS_TOUR[@]}"; do
      name=${entry%%:*}
      args=${entry#*:}
      sim_is_up || { fail "ios: the simulator is no longer booted, the tour stops before $name-$appearance"; return; }
      local scroll=0
      [[ "$args" == *@scroll* ]] && { scroll=1; args=${args//@scroll/}; }
      xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
      # shellcheck disable=SC2086
      xcrun simctl launch "$udid" "$APP_BUNDLE" -IrisFakeCapture -AppleLanguages "(de)" -AppleLocale de_DE $args >>"$out/ios/tour/launch.txt" 2>&1 || true
      sleep 7
      if ((scroll)); then
        scroll_to_end "$udid" "$out/ios/tour/$name-$appearance.ui.txt" || fail "ios: tour $name-$appearance did not scroll (see ios/tour/$name-$appearance.ui.txt)"
        sleep 1
      fi
      xcrun simctl io "$udid" screenshot "$out/ios/tour/$name-$appearance.png" >/dev/null 2>&1
      [[ -s "$out/ios/tour/$name-$appearance.png" ]] || fail "ios: tour $name-$appearance.png missing"
    done
  done
  xcrun simctl ui "$udid" appearance light >/dev/null 2>&1 || true
  xcrun simctl terminate "$udid" "$APP_BUNDLE" >/dev/null 2>&1 || true
}

# One picture of every picture of a device: the tiles carry the file name. Fail-soft: it is for the reader, the check is the next step.
contact_sheet() { # <sheet.png> <tile geometry> <columns> <directory>...
  local sheet=$1 geometry=$2 columns=$3 dir
  shift 3
  local files=()
  for dir in "$@"; do files+=("$dir"/*.png); done
  command -v magick >/dev/null 2>&1 || { say "contact sheet $sheet skipped: ImageMagick (magick) not found"; return; }
  magick montage -label '%t' "${files[@]}" -tile "${columns}x" -geometry "$geometry+6+6" -background '#1c1c1e' -fill white -pointsize 13 "$sheet" >/dev/null 2>&1 ||
    true
  [[ -s "$sheet" ]] || say "contact sheet $sheet not written"
}

# The pictures that exist must show something: none of one colour, none identical to another of its directory (a screen that did not
# change, a window the host did not draw). Every failure names its file.
check_pictures() { # <directory>...
  local result line
  command -v bun >/dev/null 2>&1 || { fail "pictures: bun not found, the pictures are not checked"; return; }
  result=$(bun scripts/proof-pictures.ts "$@" 2>&1) && return
  [[ -n "$result" ]] || fail "pictures: the check failed without a word"
  while IFS= read -r line; do [[ -n "$line" ]] && fail "pictures: ${line#FAIL: }"; done <<<"$result"
}

# --- 2. iOS
if [[ "${PROOF_IOS:-1}" != 0 ]]; then
  if [[ -z "$udid" ]]; then
    fail "no simulator '$SIM_NAME' on iOS $SIM_OS (xcrun simctl list devices available)"
    runtime_hint
  else
    phase ios-boot
    xcrun simctl erase "$udid" >/dev/null 2>&1 || true
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
    say "ios: simulator $SIM_NAME iOS $SIM_OS ($udid) booted from a clean state"
    phase ios-build
    if "${XCB[@]}" -scheme Iris -destination "platform=iOS Simulator,id=$udid" build >"$out/ios/build.log" 2>&1; then
      phase ios-run
      app="$DD/Build/Products/Debug-iphonesimulator/Iris.app"
      xcrun simctl install "$udid" "$app" && xcrun simctl launch "$udid" "$APP_BUNDLE" -IrisFakeCapture -AppleLanguages "(en)" -AppleLocale en_US ${IOS_ARGS:-} >"$out/ios/launch.txt" 2>&1
      sleep "$UI_SETTLE"
      xcrun simctl io "$udid" screenshot "$out/ios/launch.png" >/dev/null 2>&1
      # The first remote automation session on a freshly erased simulator can time out under load: one retry after a longer settle.
      scripts/mbm ui-automation snapshot-ui --simulator-id "$udid" >"$out/ios/ui-snapshot.txt" 2>&1 ||
        { sleep 20; scripts/mbm ui-automation snapshot-ui --simulator-id "$udid" >"$out/ios/ui-snapshot.txt" 2>&1; } ||
        say "ios: ui tree not read (see ios/ui-snapshot.txt), screenshot still counts"
      [[ -s "$out/ios/launch.png" ]] || fail "ios: no screenshot"
      phase ios-artifact
      artifact_spike || say "ios: artifact spike measurement failed (see ios/artifact-memory.txt)"
      artifact_screens
      phase ios-tour
      ios_tour
      for name in artifact-light artifact-dark artifact-cards-light artifact-cards-dark artifact-viewer-light artifact-viewer-dark; do
        [[ -s "$out/ios/$name.png" ]] || fail "ios: $name.png missing"
      done
    else
      fail "ios: build failed, tail of $out/ios/build.log:"
      tail -n 15 "$out/ios/build.log" | tee -a "$report"
    fi
    xcrun simctl shutdown all >/dev/null 2>&1 || true
  fi
fi

# --- 3. Mac
if [[ "${PROOF_MAC:-1}" != 0 ]]; then
  phase mac-build
  if "${XCB[@]}" -scheme IrisMac -destination 'platform=macOS' build >"$out/mac/build.log" 2>&1; then
    phase mac-run
    bin="$DD/Build/Products/Debug/IrisMac.app/Contents/MacOS/IrisMac"
    # One build, two launches: English into mac/, German into mac-de/ (window titles are localized; the run looks them up in the
    # language it runs in). The same names are expected from both.
    mac_snapshot() { # <directory> <language> <locale>
      local dir=$1 lang=$2 locale=$3
      mkdir -p "$out/$dir"
      # The flags order matters: -IrisMacSnapshot goes after -IrisMacPanelWindow (TDD §5).
      "$bin" -IrisFakeData -IrisMacPanelWindow -IrisMacSnapshot "$PWD/$out/$dir" -AppleLanguages "($lang)" -AppleLocale "$locale" >"$out/$dir/run.log" 2>&1 &
      local pid=$!
      local waited=0
      while kill -0 "$pid" 2>/dev/null && ((waited < MAC_TIMEOUT)); do
        sleep 2
        waited=$((waited + 2))
      done
      if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null
        fail "mac ($lang): snapshot run still alive after ${MAC_TIMEOUT}s, killed"
      fi
      for name in "${MAC_EXPECTED[@]}"; do
        [[ -s "$out/$dir/$name.png" ]] || fail "mac ($lang): $name.png missing"
      done
    }
    mac_snapshot mac en en_US
    mac_snapshot mac-de de de_DE
  else
    fail "mac: build failed, tail of $out/mac/build.log:"
    tail -n 15 "$out/mac/build.log" | tee -a "$report"
  fi
fi

# --- 4. look at what was written, leave nothing behind, report
phase pictures
if [[ -d "$out/ios/tour" ]]; then
  check_pictures "$out/ios" "$out/ios/tour"
  contact_sheet "$out/contact-ios.png" 200x432 12 "$out/ios" "$out/ios/tour"
fi
if [[ -d "$out/mac" ]] && compgen -G "$out/mac/*.png" >/dev/null; then
  check_pictures "$out/mac" "$out/mac-de"
  contact_sheet "$out/contact-mac.png" 260x210 10 "$out/mac"
  contact_sheet "$out/contact-mac-de.png" 260x210 10 "$out/mac-de"
fi
xcrun simctl shutdown all >/dev/null 2>&1 || true
booted=$(xcrun simctl list devices booted | grep -c Booted || true)
((booted == 0)) || fail "$booted simulator(s) still booted"
say "simulators booted: $booted"
say "load (host-wide 1-minute average, budget < 40): start $(awk 'NR == 1 {print $2}' "$loadlog"), end $(load1); peak per phase:"
awk '{ if (!($1 in p) || $2 > p[$1]) p[$1] = $2; if (!($1 in o)) { o[$1] = ++n; k[n] = $1 } } END { for (i = 1; i <= n; i++) printf "  %s %s\n", k[i], p[k[i]] }' "$loadlog" | tee -a "$report"
say "artifacts:"
find "$out" -name '*.png' -o -name '*.txt' | sort | sed 's/^/  /' | tee -a "$report"
say "contact sheets: $(ls "$out"/contact-*.png 2>/dev/null | tr '\n' ' ')"
if ((failures > 0)); then
  say "proof-apple: $failures failure(s)"
  exit 1
fi
say "proof-apple: ok -> $out"
