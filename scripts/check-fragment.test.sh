#!/usr/bin/env bash
# Test of scripts/check-fragment.sh: builds a throwaway repo per case and checks the gate's verdict.
set -uo pipefail

GATE="$(cd "$(dirname "$0")" && pwd)/check-fragment.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failures=0

new_repo() {
  rm -rf "$tmp/r" && mkdir "$tmp/r" && cd "$tmp/r" || exit 1
  git init -q -b master
  git config user.email test@example.com && git config user.name test
  mkdir -p apple/Iris .changes/unreleased
  echo base > apple/Iris/a.swift && touch .changes/unreleased/.gitkeep
  git add -A && git commit -qm 'chore: base'
  git checkout -q -b topic
}

commit() { # <message> <file>...
  local message="$1"; shift
  for f in "$@"; do mkdir -p "$(dirname "$f")"; echo "$RANDOM" >> "$f"; done
  git add -A && git commit -qm "$message"
}

expect() { # <name> <want: pass|fail> [message-fragment]
  local out rc=0
  out="$(bash "$GATE" master 2>&1)" || rc=$?
  local got=pass; [[ $rc -ne 0 ]] && got=fail
  if [[ "$got" != "$2" ]] || { [[ -n "${3:-}" ]] && ! grep -qF -- "$3" <<<"$out"; }; then
    echo "FAIL $1: want $2, got $got (rc=$rc)"; echo "$out" | sed 's/^/    /'; failures=$((failures + 1))
  else
    echo "ok   $1"
  fi
}

new_repo; expect 'empty range passes' pass
new_repo; commit 'fix(apple): handle x' apple/Iris/a.swift
expect 'fix under apple/ with no fragment fails and names changie' fail 'bunx changie new --kind'
new_repo; commit 'fix(apple): handle x' apple/Iris/a.swift; commit 'docs: note' .changes/unreleased/Fixed-1.yaml
expect 'a fragment passes' pass
new_repo; commit 'feat: new thing' apple/Packages/IrisUI/Sources/b.swift
expect 'feat with no fragment fails' fail
new_repo; commit 'fix: handle x' apple/Iris/a.swift; commit 'docs: lead' .changes/unreleased/lead.md
expect 'a lead alone is no fragment' fail
new_repo; commit 'chore: tidy' apple/Iris/a.swift
expect 'chore passes without a fragment' pass
new_repo; commit 'fix(server): x' server/src/a.ts
expect 'fix(server) under server/src with no fragment fails' fail 'bunx changie new --kind'
new_repo; commit 'feat(server): x' server/src/a.ts; commit 'docs: note' .changes/unreleased/Changed-1.yaml
expect 'feat(server) with a fragment passes' pass
new_repo; commit $'feat(server): internal\n\nChangelog: none' server/src/a.ts
expect 'the Changelog: none trailer passes for server/src' pass
new_repo; commit 'fix(server): tests only' server/src/a.test.ts server/src/pipeline/b.test.ts
expect 'fix touching only server tests passes' pass
new_repo; commit 'fix: elsewhere' server/package.json web/src/a.ts docs/a.md scripts/a.sh
expect 'fix outside apple/ and server/src passes' pass
new_repo; commit 'fix: tests, tooling, docs' apple/Tests/UITests/a.swift apple/Packages/IrisCore/Tests/T/a.swift apple/tools/gen.ts apple/Makefile.mk apple/AGENTS.md apple/Packages/IrisUI/AGENTS.md
expect 'fix touching only tests, tooling and docs passes' pass
new_repo; commit $'fix: never shipped\n\nChangelog: none' apple/Iris/a.swift
expect 'the Changelog: none trailer passes' pass
new_repo; commit 'fix!: break x' apple/Iris/a.swift
expect 'a breaking fix with no fragment fails' fail
new_repo; git checkout -q master; mkdir -p .changes/unreleased; echo 'kind: Fixed' > .changes/unreleased/Fixed-0.yaml; git add -A; git commit -qm 'chore: shipped fragment'; git checkout -q -B topic
git mv .changes/unreleased/Fixed-0.yaml .changes/unreleased/Fixed-1.yaml; commit 'fix: prune and add' apple/Iris/a.swift
expect 'a fragment git would call a rename of a pruned one passes' pass

exit $((failures > 0))
