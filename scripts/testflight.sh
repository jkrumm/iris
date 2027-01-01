#!/usr/bin/env bash
# TestFlight build of Iris from the mini: archive Release, export a signed .ipa (UPLOAD=0, default) or export-and-upload (UPLOAD=1).
#   UPLOAD=0|1   0 (default until the App Store Connect app record exists): destination `export`, the .ipa lands in .artifacts/testflight/export
#                1: destination `upload`, xcodebuild -exportArchive sends the build to App Store Connect
# Team id and the App Store Connect Team key come from op://mini/apple-developer via secrets-run (scripts/apple-signing-key.sh); the key is a
# 0600 temp file deleted on every exit, nothing secret reaches argv or a log. CFBundleVersion = "<commit count>.<UTC epoch hours>" (passed as CURRENT_PROJECT_VERSION, the Info.plists read it), never committed:
# App Store Connect rejects a repeated build number, so a same-sha weekly rebuild must still raise it (the second component).
# The marketing version (CFBundleShortVersionString) is `bun scripts/version.ts` (0.MINOR.PATCH from git, the same number the Mac release of that sha gets),
# passed as MARKETING_VERSION; the archive's Info.plists are read back and must carry it. DRY_RUN=1 prints version and build and stops.
# The same notes as the Mac release (scripts/release-notes.ts: fragments since the previous published Mac release) go two places: the history the app bundles
# (IrisCore's ReleaseNotes.json, a tracked placeholder written before the archive and restored on exit, never committed) and, after an upload, TestFlight's
# "What to Test" (scripts/testflight-notes.ts, plain text in $OUT/whats-new.txt). That step only logs when it fails: the uploaded build stays.
# `make testflight` runs this through scripts/apple-slot like every xcodebuild job (the poller's release hook wraps its make call the same way).
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/apple-signing-key.sh

UPLOAD="${UPLOAD:-0}"
case "$UPLOAD" in 0 | 1) ;; *) echo "  UPLOAD must be 0 or 1, not '$UPLOAD'" >&2; exit 1 ;; esac
APPLE_DIR="${APPLE_DIR:-apple}"
OUT="${ARTIFACTS:-.artifacts}/testflight"
ARCHIVE="$OUT/Iris.xcarchive"
EXPORT_DIR="$OUT/export"
LOG="$OUT/testflight.log"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/iris-testflight.XXXXXX")"
NOTES_JSON="$APPLE_DIR/Packages/IrisCore/Sources/IrisCore/Resources/ReleaseNotes.json"
trap 'rm -rf "$TMP_DIR"; rm -f "${KEY_FILE:-}"; git checkout --quiet -- "$NOTES_JSON" 2>/dev/null || true' EXIT

# Strictly increasing per upload: a new commit raises the first component, a rebuild of the same sha the second (1-3 dot-separated integers).
build="$(git rev-list --count HEAD).$(( $(date -u +%s) / 3600 ))"
sha="$(git rev-parse --short HEAD)"
version="$(bun scripts/version.ts)"
if [ "${DRY_RUN:-0}" = 1 ]; then
  echo "  testflight (dry run): version=$version build=$build sha=$sha"
  exit 0
fi
team="${TEAM:-$(apple_dev_field team-id)}"
paid_signing_setup
rm -rf "$OUT"
mkdir -p "$OUT"
# Written before the build, so a notes step that fails costs no archive. The mini's GitHub token is the lookup's, as in mac-release.sh.
if [ -z "${GH_TOKEN:-}" ]; then
  GH_TOKEN="$(secrets-run read op://mini/github/token 2>/dev/null || true)"
  if [ -n "$GH_TOKEN" ]; then export GH_TOKEN; else unset GH_TOKEN; fi
fi
bun install --frozen-lockfile --silent  # the pinned changie; a release worktree starts without node_modules
RELEASE_REPO="${RELEASE_REPO:-jkrumm/iris}" bun scripts/release-notes.ts --version "$version" --history "$NOTES_JSON" --text "$OUT/whats-new.txt" >/dev/null
JOBS="${SWIFT_JOBS:-2}"  # the same build-jobs cap as the Makefile and apple-proof: an uncapped archive starves the mini
echo "  testflight: version=$version build=$build sha=$sha team=<resolved> upload=$UPLOAD"
echo "  testflight: xcodebuild -jobs $JOBS"

# Runs one xcodebuild step with its whole output in $LOG; a failure prints the tail and the hints below.
step() {
  local name="$1"; shift
  echo "  $name ..."
  if ! "$@" >>"$LOG" 2>&1; then
    echo "  $name FAILED (full log: $LOG); last lines:" >&2
    tail -n 40 "$LOG" >&2
    hint
    return 1
  fi
}

hint() {
  if grep -qiE "no signing certificate|distribution certificate|Cloud signing permission|requires a development team" "$LOG"; then
    cat >&2 <<'MSG'
  Signing needs an Apple Distribution identity and cloud signing did not provide one. Either:
    - the Account Holder gives the Team key the Admin role (App Store Connect > Users and Access > Integrations > Team Keys; cloud-managed
      certificates need Admin or Account Holder rights), or
    - an Apple Distribution certificate with its private key is added to the mini's login keychain (Account Holder: Certificates, Identifiers & Profiles).
  This script never creates certificates.
MSG
  fi
  if grep -qiE "doesn.t (include|support) the (com\.apple\.security\.application-groups entitlement|App Groups? capability)|App Group .*(not (found|registered)|cannot be)" "$LOG"; then
    echo "  The App Group group.com.jkrumm.iris is missing from the portal: the Account Holder creates it (Identifiers > App Groups) and adds it to the first three App IDs (com.jkrumm.iris.share holds no group and needs only automatic registration)." >&2
  fi
  if grep -qiE "com\.jkrumm\.iris\.share" "$LOG" && grep -qiE "No profiles for|Provisioning profile|could not be registered|App ID" "$LOG"; then
    echo "  Automatic signing could not register com.jkrumm.iris.share: the Account Holder creates the App ID (Identifiers > App IDs, no capabilities beyond Keychain sharing); keep the share target and raise one Errand with that step." >&2
  fi
  if grep -qiE "No profiles for|Cannot find|app record|appstoreconnect.*not found|App Store Connect app" "$LOG" && [ "$UPLOAD" = 1 ]; then
    echo "  If the upload names a missing app: the App Store Connect app record for com.jkrumm.iris is created by the Account Holder first." >&2
  fi
}

(cd "$APPLE_DIR" && ../scripts/xcodegen generate --quiet) >>"$LOG" 2>&1 || { echo "  xcodegen failed (see $LOG)" >&2; exit 1; }

step "archive (Release, generic/platform=iOS)" \
  scripts/xcb-retry --watch xcodebuild archive -packageAuthorizationProvider netrc -project "$APPLE_DIR/Iris.xcodeproj" -scheme Iris -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" -derivedDataPath "$PWD/$APPLE_DIR/.dd.noindex" \
  -jobs "$JOBS" \
  "${SIGNING_ARGS[@]}" DEVELOPMENT_TEAM="$team" MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" IRIS_BUILD_SHA="$sha"

# Every bundle of the archive (the app and its extensions) carries the computed version.
while IFS= read -r plist; do
  got="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
  [ "$got" = "$version" ] || { echo "  $plist has version $got, not $version" >&2; exit 1; }
  echo "  $(basename "$(dirname "$plist")"): $got"
done < <(find "$ARCHIVE/Products/Applications" -name Info.plist -path '*.app/Info.plist' -o -name Info.plist -path '*.appex/Info.plist')

# All four bundles are in the archive: the app, its widgets, its notification extension and the share sheet.
for id in com.jkrumm.iris com.jkrumm.iris.widgets com.jkrumm.iris.notifications com.jkrumm.iris.share; do
  found=0
  while IFS= read -r plist; do
    if [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = "$id" ]; then found=1; fi
  done < <(find "$ARCHIVE/Products/Applications" -name Info.plist -path '*.app/Info.plist' -o -name Info.plist -path '*.appex/Info.plist')
  [ "$found" = 1 ] || { echo "  the archive holds no bundle $id" >&2; exit 1; }
done

# The export options: the tracked template plus the team id and the destination, in a temp copy.
options="$TMP_DIR/ExportOptions.plist"
cp "$APPLE_DIR/ExportOptions.plist" "$options"
/usr/libexec/PlistBuddy -c "Add :teamID string $team" "$options"
/usr/libexec/PlistBuddy -c "Add :destination string $([ "$UPLOAD" = 1 ] && echo upload || echo export)" "$options"

step "export (destination $([ "$UPLOAD" = 1 ] && echo upload || echo export))" \
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" -exportOptionsPlist "$options" "${SIGNING_ARGS[@]}"

if [ "$UPLOAD" = 1 ]; then
  echo "  uploaded $version build $build ($sha) to App Store Connect; processing takes a few minutes, then the internal group's automatic distribution takes over"
  # What to Test: waits for the build to finish processing (TESTFLIGHT_NOTES_WAIT_MIN, default 15), then sets the text. A failure is a line, never a failed release.
  bun scripts/testflight-notes.ts --version "$version" --build "$build" --file "$OUT/whats-new.txt" ||
    echo "  What to Test not set (the build is uploaded): bun scripts/testflight-notes.ts --version $version --build $build --file $OUT/whats-new.txt" >&2
  exit 0
fi

ipa="$(find "$EXPORT_DIR" -name '*.ipa' | head -n 1)"
[ -n "$ipa" ] || { echo "  export produced no .ipa in $EXPORT_DIR" >&2; exit 1; }
unzip -q "$ipa" -d "$TMP_DIR/ipa"
app="$(find "$TMP_DIR/ipa/Payload" -maxdepth 1 -name '*.app' | head -n 1)"
echo "  exported $ipa"
echo "  signature of $(basename "$app") (the team id, the Authority chain):"
codesign -dvv "$app" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Signed Time)=' | sed 's/^/    /'
codesign -d --entitlements :- "$app" >"$TMP_DIR/entitlements.plist" 2>/dev/null || true
echo "  aps-environment: $(/usr/libexec/PlistBuddy -c 'Print :aps-environment' "$TMP_DIR/entitlements.plist" 2>/dev/null || echo '<none>')"
# Each extension is signed by the same team and holds the Keychain group (the team prefix is cut: nothing but the group name is logged).
extensions=0
for appex in "$app"/PlugIns/*.appex; do
  extensions=$((extensions + 1))
  codesign -d --entitlements :- "$appex" >"$TMP_DIR/appex.plist" 2>/dev/null || true
  group="$(/usr/libexec/PlistBuddy -c 'Print :keychain-access-groups:0' "$TMP_DIR/appex.plist" 2>/dev/null || true)"
  echo "  $(codesign -dvv "$appex" 2>&1 | sed -n 's/^Identifier=//p'): keychain group ${group#*.}"
done
[ "$extensions" = 3 ] || { echo "  the exported app holds $extensions extensions, not 3 (widgets, notifications, share)" >&2; exit 1; }
