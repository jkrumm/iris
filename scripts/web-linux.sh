#!/usr/bin/env bash
# Runs web/'s e2e in the pinned Playwright image: web-linux.sh <image> check|update.
# The tree is copied into the container, never bind-mounted: the mini's Colima VM mounts only a few paths and an
# unlisted bind mount is an empty directory, not an error. `update` re-records web/tests/__screenshots__ from nothing.
set -euo pipefail

image=$1 mode=$2
baselines=web/tests/__screenshots__
cd "$(dirname "${BASH_SOURCE[0]}")/.."

case $mode in
  check) command='bun run build:check && WEB_VISUAL=1 bun run test:e2e' exclude= ;;
  update) command='WEB_VISUAL=1 bun run test:e2e:update' exclude=$baselines/ ;;
  *) echo "usage: web-linux.sh <image> check|update" >&2 && exit 2 ;;
esac

# What git would commit from this tree: tracked and untracked-but-not-ignored, without files deleted and not yet staged.
list_files() {
  git ls-files -z --cached --others --exclude-standard | while IFS= read -r -d '' path; do
    [[ -n $exclude && $path == "$exclude"* ]] && continue
    if [[ -e $path || -L $path ]]; then printf '%s\0' "$path"; fi
  done
}

out=$(mktemp -d)
container=$(docker create --ipc=host -w /tmp "$image" sh -c \
  "npm install -g \"bun@\$(node -p \"require('./package.json').packageManager.split('@')[1]\")\" >/dev/null 2>&1 && cd web && bun install --frozen-lockfile && $command")
trap 'docker rm -f -v "$container" >/dev/null; rm -rf "$out"' EXIT

# /tmp exists in the image, so the tar needs no path prefix (bsdtar and GNU tar spell that differently).
list_files | COPYFILE_DISABLE=1 tar --no-xattrs --null -T - -cf - | docker cp - "$container:/tmp"
status=0
docker start -a "$container" || status=$?
# The diffs of a failed run are only in the container.
for report in web/test-results web/playwright-report; do
  rm -rf "$report"
  docker cp "$container:/tmp/$report" "$report" 2>/dev/null || true
done
((status == 0)) || exit "$status"

if [[ $mode == update ]]; then
  docker cp "$container:/tmp/$baselines" "$out/"
  rm -rf "$baselines"
  mv "$out/__screenshots__" "$baselines"
fi
