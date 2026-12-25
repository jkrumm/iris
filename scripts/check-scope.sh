#!/usr/bin/env bash
# check-scope.sh [base-ref] (default origin/master) — which suites `make check-fast` needs for this tree against its merge base,
# uncommitted and untracked files included: `apple` when every changed path is under apple/ or .changes/ or is an AGENTS.md,
# `apple web` when one of them is also read by web/, else `full` (no base, no change, or any other path).
set -euo pipefail

base="$(git merge-base "${1:-origin/master}" HEAD 2>/dev/null)" || { echo full; exit 0; }
changed="$(git diff --no-renames --name-only "$base" && git ls-files --others --exclude-standard)" || { echo full; exit 0; }
[[ -n "$changed" ]] || { echo full; exit 0; }

scope=apple
while IFS= read -r path; do
  case "$path" in
    # web/ embeds these: its bundle lands in Resources/Artifact, and its theme test reads the two Swift files.
    apple/Packages/IrisUI/Sources/IrisUI/Resources/Artifact/* | */ArtifactTheme.swift | */BasaltTokens.generated.swift) scope="apple web" ;;
  esac
  case "$path" in
    apple/* | .changes/* | AGENTS.md | */AGENTS.md) ;;
    *) echo full; exit 0 ;;
  esac
done <<<"$changed"
echo "$scope"
