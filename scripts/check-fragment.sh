#!/usr/bin/env bash
# Release-notes gate (repo-standards release.md): a branch with a feat or fix commit under the product paths (the apps and server/src) must add a changie
# fragment under .changes/unreleased/. A commit that needs no release note says so with the trailer "Changelog: none"
# (no user-visible effect, or the fix of a bug that never shipped).
#
# usage: scripts/check-fragment.sh [base-ref]   (default origin/master; run inside the repo to check)
set -euo pipefail

BASE_REF="${1:-origin/master}"

# What changes the Mac or iOS app, or what the server does, for its user. web/ reaches the apps only through its committed bundle under apple/.
# Not tests, build tooling or docs. A server-only fragment starts no build: it goes out with the next release (scripts/release-hooks.sh).
PRODUCT_PATHS=(
  apple server/src
  ':(exclude)apple/Tests' ':(exclude)apple/Packages/*/Tests/*' ':(exclude)apple/tools'
  ':(exclude)apple/Makefile.mk' ':(exclude,glob)apple/**/*.md'
  ':(exclude,glob)server/src/**/*.test.ts'
)

# CI checks out without a base branch, so the gate is the local one.
if ! git rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null; then
  echo "check-fragment: $BASE_REF not found; gate skipped" >&2
  exit 0
fi
base="$(git merge-base "$BASE_REF" HEAD)"

offenders=()
while IFS= read -r commit; do
  [[ -n "$commit" ]] || continue
  subject="$(git log -1 --format=%s "$commit")"
  [[ "$subject" =~ ^(feat|fix)(\([^\)]*\))?!?: ]] || continue
  message="$(git log -1 --format=%B "$commit")"
  if grep -qix 'Changelog: none' <<<"$message"; then continue; fi
  [[ -n "$(git diff-tree --no-commit-id --name-only -r "$commit" -- "${PRODUCT_PATHS[@]}")" ]] || continue
  offenders+=("$(git log -1 --format='%h %s' "$commit")")
done < <(git log --no-merges --format=%H "$base..HEAD")

if [[ ${#offenders[@]} -eq 0 ]]; then
  exit 0
fi

# What counts as a new fragment must match has_new_fragment in scripts/release-hooks.sh.
# --no-renames: a branch that prunes a shipped fragment and adds a similar one must still count as an addition.
added="$(git diff --no-renames --name-only --diff-filter=A "$base" HEAD -- '.changes/unreleased/*.yaml')"
if [[ -n "$added" ]]; then
  exit 0
fi

{
  echo "check-fragment: feat/fix commits change the app or the server, and the branch adds no release-note fragment:"
  printf '  %s\n' "${offenders[@]}"
  echo "Write one sentence for the user, in the same commit:"
  echo "  bunx changie new --kind <Added|Changed|Fixed|Removed|Security> --body \"<sentence>\" --interactive=false"
  echo "A change with no user-visible effect carries the trailer 'Changelog: none' in its commit message."
} >&2
exit 1
