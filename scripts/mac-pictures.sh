#!/usr/bin/env bash
# mac-pictures.sh — the Mac app on its fakes draws its own windows, English into <out>/mac/ and German into <out>/mac-de/
# (window titles are localized; the run looks them up in the language it runs in), and the pictures are checked.
#
#   scripts/mac-pictures.sh <built IrisMac binary> <out directory>
#
# `make proof-apple` runs it on the mini, apple.yml's check-apple job on a hand start with `pictures=true`. Every failure is a
# "FAIL: <what>" line on stdout; exit 0 only when there is none: every expected PNG exists, no run reported a problem
# (FAILED.txt), no picture is of one colour or byte-identical to another of its directory (scripts/proof-pictures.ts).
# Env: MAC_TIMEOUT (seconds per language, default 600: one language took 267 s on the mini at a load of 24 to 38).
set -uo pipefail

(($# == 2)) || { echo "usage: scripts/mac-pictures.sh <IrisMac binary> <out directory>" >&2; exit 2; }
bin=$1
mkdir -p "$2/mac" "$2/mac-de" || exit 1
out=$(cd "$2" && pwd)
cd "$(dirname "$0")/.." || exit 1
[[ -x "$bin" ]] || { echo "FAIL: no app binary at $bin"; exit 1; }
MAC_TIMEOUT=${MAC_TIMEOUT:-600}
# The same names are expected from both languages.
MAC_EXPECTED=(menu menu-dark menu-loading menu-loading-dark menu-offline menu-offline-dark window-all window-all-dark window-shell window-shell-dark speaker-menu window-thread window-chat-mermaid window-details
  window-details-dark window-details-longest window-details-longest-dark window-details-failed window-delete-dialog window-details-thread window-running
  window-steps window-streaming window-filtered window-new window-composer window-composer-dark window-model-menu window-model-menu-dark window-sent tooltip-icon tooltip-icon-dark tooltip-disabled
  tooltip-disabled-dark tooltip-shortcut tooltip-shortcut-dark tooltip-long-de tooltip-long-de-dark window-answered window-transcript
  settings-connection settings-connection-dark settings-connection-unreadable settings-models settings-models-dark settings-recording settings-recording-dark settings-recording-downloading settings-recording-failed settings-recording-ready
  settings-recording-unsupported settings-general settings-general-dark settings-general-approval settings-general-update window-list-loading window-list-offline window-unreachable window-update
  sidebar-connected sidebar-unreachable sidebar-unreadable onboarding recording recording-dark recording-refused window-toolbar-transcribe window-toolbar-transcribe-dark
  window-toolbar-stop window-toolbar-stop-dark window-filter window-filter-dark window-filter-active window-library-chats window-library-chats-dark
  window-library-transcripts window-library-transcripts-dark window-library-all window-library-all-dark window-library-favorites
  window-library-favorites-dark window-library-archive window-library-archive-dark artifact-cards artifact-cards-dark artifact-viewer
  artifact-viewer-dark window-thread-failed window-details-transcript window-details-transcript-dark window-conversation window-conversation-dark
  window-conversation-largest window-conversation-largest-dark window-480-largest window-480-largest-dark
  window-toolbar-detail-conversation window-toolbar-detail-conversation-dark window-toolbar-detail-transcript window-toolbar-detail-transcript-dark
  window-transcript-pane window-transcript-pane-dark recording-longmic recording-nopreview agents agents-dark
  window-700 window-700-dark window-480-chat window-480-chat-dark window-480-list window-480-list-dark window-480-agents window-480-agents-dark
  window-receiver window-receiver-dark ask-empty ask-continue ask-busy ask-answered ask-answered-dark ask-queued ask-failed ask-not-set-up)

failures=0
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

snapshot() { # <directory> <language> <locale>
  local dir="$out/$1" lang=$2 locale=$3
  # The flags order matters: -IrisMacSnapshot goes after -IrisMacPanelWindow (TDD §5).
  "$bin" -IrisFakeData -IrisPresets -IrisMacPanelWindow -IrisMacSnapshot "$dir" -AppleLanguages "($lang)" -AppleLocale "$locale" >"$dir/run.log" 2>&1 &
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
  local name line
  for name in "${MAC_EXPECTED[@]}"; do
    [[ -s "$dir/$name.png" ]] || fail "mac ($lang): $name.png missing"
  done
  [[ -f "$dir/FAILED.txt" ]] || return 0
  while IFS= read -r line; do [[ -n "$line" ]] && fail "mac ($lang): $line"; done <"$dir/FAILED.txt"
}
snapshot mac en en_US
snapshot mac-de de de_DE

if ! result=$(bun scripts/proof-pictures.ts "$out/mac" "$out/mac-de" 2>&1); then
  [[ -n "$result" ]] || fail "pictures: the check failed without a word"
  while IFS= read -r line; do [[ -n "$line" ]] && fail "pictures: ${line#FAIL: }"; done <<<"$result"
fi
((failures == 0))
