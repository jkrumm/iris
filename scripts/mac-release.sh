#!/usr/bin/env bash
# Builds, signs and publishes a Sparkle release of the Mac app (TDD §5 "Updates"): `make mac-release IDENTITY=... [PUBLISH=...]`.
#
#   IDENTITY=development   Apple Development signature of the paid team, no notarization. For the pipeline proof; a draft only.
#   IDENTITY=developer-id  Developer ID Application signature, notarized and stapled with the ASC Team key. Needs the certificate
#                          (with its private key) in the login keychain: the Account Holder creates it, not this script.
#   PUBLISH=draft          a draft GitHub release: `releases/latest` never serves it (default for development)
#   PUBLISH=release        a published release: every installed app finds it (default for developer-id; needs a clean tree)
#   Both need the released commit (HEAD, or a resumed archive's) on origin: it is the release's target.
#
# Version: MARKETING_VERSION = `bun scripts/version.ts` (0.MINOR.PATCH from git, deterministic for the sha; the TestFlight build of the same sha gets the
# same number), CURRENT_PROJECT_VERSION = `git rev-list --count HEAD` (what Sparkle compares). The tag is mac-v<version>-<build>. The release notes are
# the changie fragments added since the previous published Mac release (scripts/release-notes.ts; "Maintenance release." when there are none and no lead):
# generate_appcast embeds the .html next to the zip as the item's description (Sparkle's update dialog), and the GitHub release body is
# the same text as markdown. That page also holds the last ten releases with notes, each keyed by its build, and Sparkle hides the installed
# build and everything older, so a skipped version's notes show in the update window. The app bundles the same history (this release's notes, then
# the earlier published ones, newest first) as ReleaseNotes.json for its What's new sheet; it is written into the tracked placeholder before
# the archive and restored on exit, never committed. DRY_RUN=1 prints version, tag, notes and that history and stops.
#
# Steps: xcodegen, archive IrisMac (Release), check the signature (team,
# Hardened Runtime, audio-input, no sandbox), [notarize + staple], ditto zip, appcast through `generate_appcast`, verify the
# appcast's EdDSA signature against the zip, `gh release create` with the zip + appcast.xml. Nothing is written back to the repo.
#
# Secrets (never in argv or a log, except the signing keychain's password, which `security unlock-keychain` only takes as -p): team id and the ASC Team key from op://mini/apple-developer via secrets-run (never `op`),
# the Sparkle EdDSA key from SPARKLE_KEY_FILE (default ~/.local/state/apple-developer/sparkle-ed25519.key, `generate_keys -x`):
# `sign_update` and `generate_appcast` hang on the login keychain's access prompt when run headless, so the key file is the path.
# The GitHub token is the mini's (op://mini/github/token) unless GH_TOKEN is set.
# `make mac-release` runs this through scripts/apple-slot like every xcodebuild job; a bare call takes `scripts/apple-slot timeout 2400 make mac-release ...`.
#
# Notarization can queue for hours (first submissions especially): NOTARY_TIMEOUT (default 30m) bounds the wait. The submission id and the resume
# command are printed before the wait, so a run that times out or is killed there keeps them; RESUME_BUILD=<build> RESUME_NOTARY_ID=<id> picks the same archive up again (no rebuild, no
# re-sign: a changed byte would void the submission) and waits on that submission. Version, notes, name and target then come
# from the commit that archive was built from (its IrisBuildSHA), not from HEAD; DRY_RUN=1 shows them.
#
# SIGNING_ONLY=1 stops after the signature check (no zip, no release). The team key helpers are scripts/apple-signing-key.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${IDENTITY:-}"
case "$IDENTITY" in
  development) PUBLISH="${PUBLISH:-draft}" ;;
  developer-id) PUBLISH="${PUBLISH:-release}" ;;
  *) echo "  IDENTITY must be development or developer-id (make mac-release IDENTITY=development)" >&2; exit 1 ;;
esac
case "$PUBLISH" in
  draft | release) ;;
  *) echo "  PUBLISH must be draft or release, not '$PUBLISH'" >&2; exit 1 ;;
esac
if [ "$IDENTITY" = "development" ] && [ "$PUBLISH" = "release" ]; then
  echo "  refusing: a development-signed, un-notarized build must not become releases/latest (use PUBLISH=draft)" >&2
  exit 1
fi

REPO="${RELEASE_REPO:-jkrumm/iris}"
APPLE_DIR="${APPLE_DIR:-apple}"
SPARKLE_KEY_FILE="${SPARKLE_KEY_FILE:-$HOME/.local/state/apple-developer/sparkle-ed25519.key}"
BUILD="${RESUME_BUILD:-$(git rev-list --count HEAD)}"
WORK="$PWD/.artifacts/mac-release/$BUILD"
ARCHIVE="$WORK/IrisMac.xcarchive"
UPLOAD="$WORK/upload"
DERIVED="$PWD/$APPLE_DIR/.dd.noindex"
JOBS="${SWIFT_JOBS:-2}"  # the same build-jobs cap as the Makefile and apple-proof
# What is released: HEAD, or on a resume the commit the archive was built from, whatever HEAD is by now.
if [ -n "${RESUME_BUILD:-}" ]; then
  INFO="$ARCHIVE/Products/Applications/IrisMac.app/Contents/Info.plist"
  [ -r "$INFO" ] || { echo "  RESUME_BUILD=$BUILD: no archived app at $ARCHIVE" >&2; exit 1; }
  BUILT="$(/usr/libexec/PlistBuddy -c 'Print :IrisBuildSHA' "$INFO")"
  SHA="$(git rev-parse --verify --quiet "$BUILT^{commit}")" ||
    { echo "  RESUME_BUILD=$BUILD: the archive's IrisBuildSHA '$BUILT' is no commit of this clone" >&2; exit 1; }
  MARKETING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")"
else
  SHA="$(git rev-parse HEAD)"
  MARKETING="$(bun scripts/version.ts)"
fi
KEY_FILE=""
NOTES_TMP="$(mktemp -d)"
# The bundled history (IrisCore's resource): a tracked placeholder the build overwrites.
NOTES_JSON="$APPLE_DIR/Packages/IrisCore/Sources/IrisCore/Resources/ReleaseNotes.json"
cleanup() {
  [ -z "$KEY_FILE" ] || rm -f "$KEY_FILE"
  rm -rf "$NOTES_TMP"
  git checkout --quiet -- "$NOTES_JSON" 2>/dev/null || true
}
trap cleanup EXIT

# --- release notes -------------------------------------------------------------------------------------------------------

# Written before the build, so a notes step that fails costs no archive and no notarization.
if [ -z "${GH_TOKEN:-}" ]; then
  GH_TOKEN="$(secrets-run read op://mini/github/token 2>/dev/null || true)"
  if [ -n "$GH_TOKEN" ]; then export GH_TOKEN; else unset GH_TOKEN; fi
fi
bun install --frozen-lockfile --silent  # the pinned changie; a release worktree starts without node_modules
RELEASE_REPO="$REPO" bun scripts/release-notes.ts --head "$SHA" --version "$MARKETING" --build "$BUILD" --html "$NOTES_TMP/notes.html" --history "$NOTES_TMP/history.json" \
  --name "$NOTES_TMP/name.txt" >"$NOTES_TMP/notes.md"
# `v<version>`, or `v<version> — <title>` when the lead has a title: the GitHub release name, and the appcast item's title below.
RELEASE_NAME="$(cat "$NOTES_TMP/name.txt")"

if [ "${DRY_RUN:-0}" = 1 ]; then
  echo "  mac-release (dry run): target=$SHA version=$MARKETING build=$BUILD tag=mac-v$MARKETING-$BUILD name=$RELEASE_NAME identity=$IDENTITY publish=$PUBLISH"
  cat "$NOTES_TMP/notes.md"
  echo "  history the app would bundle:"
  cat "$NOTES_TMP/history.json"
  exit 0
fi

for tool in xcodebuild bun codesign ditto jq secrets-run xcrun; do
  command -v "$tool" >/dev/null || { echo "  missing tool: $tool" >&2; exit 1; }
done
[ -r "$SPARKLE_KEY_FILE" ] || { echo "  no Sparkle EdDSA key file at $SPARKLE_KEY_FILE (generate_keys -x <file>, or SPARKLE_KEY_FILE=)" >&2; exit 1; }
# GitHub rejects a target commit it does not have (422 target_commitish), a draft included.
[ -n "$(git branch -r --contains "$SHA" 2>/dev/null)" ] || { echo "  $SHA is not on origin (push first)" >&2; exit 1; }
if [ "$PUBLISH" = "release" ]; then
  [ -z "$(git status --porcelain)" ] || { echo "  refusing a release from a dirty tree" >&2; exit 1; }
fi

# --- secrets -------------------------------------------------------------------------------------------------------------

. scripts/apple-signing-key.sh
TEAM="${TEAM:-$(apple_dev_field team-id)}"
paid_signing_setup
KEY_ID="$ASC_KEY_ID"
ISSUER="$ASC_ISSUER_ID"

# --- build ---------------------------------------------------------------------------------------------------------------

# Hardened Runtime and a secure timestamp are what notarization asks for; they cost nothing on a development build.
# CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO keeps Xcode from adding get-task-allow, which notarization refuses.
SIGN=(DEVELOPMENT_TEAM="$TEAM" MARKETING_VERSION="$MARKETING" CURRENT_PROJECT_VERSION="$BUILD" IRIS_BUILD_SHA="$(git rev-parse --short HEAD)" ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
AUTH=()
case "$IDENTITY" in
  development)
    # Xcode creates or fetches the team's Apple Development certificate through the ASC Team key.
    SIGN+=(CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development")
    AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY_FILE" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER")
    ;;
  developer-id)
    # The Developer ID identity lives in a dedicated keychain (on the user search list, partition list allows codesign) that a
    # reboot leaves locked. The password file is 0600 and outside every repo; the password is read once, only into this call.
    SIGNING_KEYCHAIN="${SIGNING_KEYCHAIN:-$HOME/Library/Keychains/iris-signing.keychain-db}"
    SIGNING_KEYCHAIN_PASS_FILE="${SIGNING_KEYCHAIN_PASS_FILE:-$HOME/.local/state/apple-developer/signing-keychain.pass}"
    if [ -r "$SIGNING_KEYCHAIN_PASS_FILE" ] && [ -e "$SIGNING_KEYCHAIN" ]; then
      security unlock-keychain -p "$(cat "$SIGNING_KEYCHAIN_PASS_FILE")" "$SIGNING_KEYCHAIN" ||
        { echo "  could not unlock $SIGNING_KEYCHAIN" >&2; exit 1; }
    fi
    if ! security find-identity -v -p codesigning | grep -q "Developer ID Application.*($TEAM)"; then
      echo "  no 'Developer ID Application' identity of the paid team in the login keychain: the Account Holder creates the certificate" >&2
      echo "  (docs/research/2026-11-04-apple-paid-team.md); import the .p12 with its private key, then re-run" >&2
      exit 1
    fi
    SIGN+=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application")
    ;;
esac

echo "  mac-release: identity=$IDENTITY publish=$PUBLISH version=$MARKETING build=$BUILD team=<resolved>"
if [ -n "${RESUME_BUILD:-}" ]; then
  rm -rf "$UPLOAD"
  mkdir -p "$UPLOAD"
else
rm -rf "$WORK"
mkdir -p "$UPLOAD"
cp "$NOTES_TMP/history.json" "$NOTES_JSON"
(cd "$APPLE_DIR" && ../scripts/xcodegen generate --spec project.yml >/dev/null)
echo "  mac-release: xcodebuild -jobs $JOBS"
scripts/xcb-retry --watch xcodebuild archive -packageAuthorizationProvider netrc -project "$APPLE_DIR/Iris.xcodeproj" -scheme IrisMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" -derivedDataPath "$DERIVED" \
  -jobs "$JOBS" \
  ${AUTH[@]+"${AUTH[@]}"} "${SIGN[@]}"
fi

APP="$ARCHIVE/Products/Applications/IrisMac.app"
[ -d "$APP" ] || { echo "  archive holds no IrisMac.app at $APP" >&2; exit 1; }

# --- the signature -------------------------------------------------------------------------------------------------------

check_signature() {
  local app="$1" info ents
  codesign --verify --deep --strict "$app"
  info="$(codesign -dvv "$app" 2>&1)"
  ents="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)"
  grep -E 'Authority=|TeamIdentifier=|flags=|Timestamp=|Identifier=' <<<"$info"
  # Here-strings, not `printf | grep -q`: under pipefail a grep that exits early SIGPIPEs the printf.
  grep -q "TeamIdentifier=$TEAM" <<<"$info" || { echo "  signature is not the paid team's" >&2; return 1; }
  grep -Eq 'flags=0x[0-9a-f]+\(.*runtime' <<<"$info" || { echo "  Hardened Runtime is off" >&2; return 1; }
  grep -q '^Timestamp=' <<<"$info" || { echo "  no secure timestamp" >&2; return 1; }
  grep -q 'com.apple.security.device.audio-input' <<<"$ents" || { echo "  audio-input entitlement missing" >&2; return 1; }
  if grep -q 'com.apple.security.app-sandbox' <<<"$ents"; then echo "  the app is sandboxed" >&2; return 1; fi
  if grep -q 'com.apple.security.get-task-allow' <<<"$ents"; then echo "  get-task-allow is set (notarization refuses it)" >&2; return 1; fi
}
# Sparkle ships its helpers (Autoupdate, Updater.app, the XPC services) ad-hoc signed, and Xcode only re-signs the framework itself:
# notarization refuses them ("not signed with a valid Developer ID certificate", no secure timestamp). Re-sign inside out with the
# identity, then the app, whose seal covers the framework; the app keeps its entitlements.
resign_sparkle() {
  local id fw ents item
  id="$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .*($TEAM)\)\".*/\1/p" | head -n 1)"
  [ -n "$id" ] || { echo "  no Developer ID Application identity for team $TEAM" >&2; return 1; }
  fw="$APP/Contents/Frameworks/Sparkle.framework"
  ents="$WORK/app.entitlements"
  codesign -d --entitlements - --xml "$APP" >"$ents" 2>/dev/null
  for item in "$fw"/Versions/B/XPCServices/*.xpc "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Updater.app" "$fw"; do
    [ -e "$item" ] || continue
    codesign --force --options runtime --timestamp --sign "$id" "$item"
  done
  codesign --force --options runtime --timestamp --entitlements "$ents" --sign "$id" "$APP"
}
if [ "$IDENTITY" = "developer-id" ] && [ -z "${RESUME_BUILD:-}" ]; then resign_sparkle; fi

check_signature "$APP"
[ "${SIGNING_ONLY:-0}" != "1" ] || { echo "  SIGNING_ONLY: stopping after the signature check"; exit 0; }

# --- notarize (Developer ID only) ----------------------------------------------------------------------------------------

if [ "$IDENTITY" = "developer-id" ]; then
  NOTARY_TIMEOUT="${NOTARY_TIMEOUT:-30m}"
  NOTARY_ID="${RESUME_NOTARY_ID:-}"
  if [ -z "$NOTARY_ID" ]; then
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/notary.zip"
    SUBMITTED="$(xcrun notarytool submit "$WORK/notary.zip" --key "$KEY_FILE" --key-id "$KEY_ID" --issuer "$ISSUER" \
      --output-format json)" || { echo "  notarytool submit failed: $SUBMITTED" >&2; exit 1; }
    NOTARY_ID="$(jq -r '.id // empty' <<<"$SUBMITTED" || true)"
    [ -n "$NOTARY_ID" ] || { echo "  notarytool submit returned no submission id: $SUBMITTED" >&2; exit 1; }
  fi
  # Printed before the wait, so a run stopped while it waits still leaves the resume command.
  RESUME="RESUME_BUILD=$BUILD RESUME_NOTARY_ID=$NOTARY_ID make mac-release IDENTITY=$IDENTITY PUBLISH=$PUBLISH"
  echo "  notarytool: submitted id=$NOTARY_ID; to continue: $RESUME"
  # `wait` exits 0 on an Invalid verdict: read the status, and show Apple's log when it is not Accepted.
  NOTARY="$(xcrun notarytool wait "$NOTARY_ID" --key "$KEY_FILE" --key-id "$KEY_ID" --issuer "$ISSUER" \
    --timeout "$NOTARY_TIMEOUT" --output-format json || true)"
  NOTARY_STATUS="$(jq -r '.status // empty' <<<"$NOTARY" || true)"
  echo "  notarytool: id=$NOTARY_ID status=${NOTARY_STATUS:-unknown}"
  if [ "$NOTARY_STATUS" != "Accepted" ]; then
    echo "  to continue: $RESUME" >&2
    xcrun notarytool log "$NOTARY_ID" --key "$KEY_FILE" --key-id "$KEY_ID" --issuer "$ISSUER" >&2 || true
    echo "  notarization was not accepted" >&2
    exit 1
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  /usr/sbin/spctl --assess --type execute --verbose=2 "$APP"
fi

# --- archive, appcast ----------------------------------------------------------------------------------------------------

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(plist CFBundleShortVersionString)"
[ "$(plist CFBundleVersion)" = "$BUILD" ] || { echo "  CFBundleVersion is not $BUILD" >&2; exit 1; }
# The app and every extension carry the computed version (a resumed build keeps the version it was archived with).
if [ -z "${RESUME_BUILD:-}" ]; then
  while IFS= read -r info; do
    got="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")"
    [ "$got" = "$MARKETING" ] || { echo "  $info has version $got, not $MARKETING" >&2; exit 1; }
  done < <(find "$APP/Contents" -name Info.plist -path '*/Contents/Info.plist' -not -path '*/Frameworks/*')
fi
TAG="mac-v$VERSION-$BUILD"
ZIP="IrisMac-$VERSION-$BUILD.zip"
# The stapled app is what gets zipped, and the zip is signed last (stapling changes bytes).
ditto -c -k --sequesterRsrc --keepParent "$APP" "$UPLOAD/$ZIP"

NOTES_HTML="$UPLOAD/${ZIP%.zip}.html"  # the archive's name: generate_appcast embeds it (no DOCTYPE or body tags) as the item's CDATA description
cp "$NOTES_TMP/notes.html" "$NOTES_HTML"

# The tools of the pinned Sparkle package (matches the framework in the app); a manual download is the fallback.
SPARKLE_BIN="${SPARKLE_BIN:-}"
if [ -z "$SPARKLE_BIN" ]; then
  for dir in "$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin" "$HOME"/.local/share/sparkle/*/bin; do
    [ -x "$dir/generate_appcast" ] && { SPARKLE_BIN="$dir"; break; }
  done
fi
[ -x "$SPARKLE_BIN/generate_appcast" ] || { echo "  Sparkle tools not found (set SPARKLE_BIN)" >&2; exit 1; }

"$SPARKLE_BIN/generate_appcast" --ed-key-file "$SPARKLE_KEY_FILE" --embed-release-notes \
  --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" "$UPLOAD"
APPCAST="$UPLOAD/appcast.xml"
bun scripts/release-notes.ts appcast "$APPCAST" "$VERSION" "$RELEASE_NAME"
SIG="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' "$APPCAST" | head -n 1)"
[ -n "$SIG" ] || { echo "  appcast has no sparkle:edSignature" >&2; exit 1; }
grep -q "sparkle:shortVersionString>$VERSION<" "$APPCAST" || { echo "  appcast short version is not $VERSION" >&2; exit 1; }
grep -q "<description>" "$APPCAST" || { echo "  appcast item has no release notes" >&2; exit 1; }
grep -q "sparkle:version>$BUILD<" "$APPCAST" || { echo "  appcast version is not $BUILD" >&2; exit 1; }
"$SPARKLE_BIN/sign_update" --verify --ed-key-file "$SPARKLE_KEY_FILE" "$UPLOAD/$ZIP" "$SIG"
echo "  appcast signature verifies against $ZIP"

# --- publish -------------------------------------------------------------------------------------------------------------

FLAGS=(--repo "$REPO" --target "$SHA" --title "$RELEASE_NAME" --notes-file "$NOTES_TMP/notes.md")
if [ "$PUBLISH" = "draft" ]; then FLAGS+=(--draft); fi
gh release create "$TAG" "$UPLOAD/$ZIP" "$APPCAST" "${FLAGS[@]}"
echo "  released $TAG ($PUBLISH): $ZIP + appcast.xml"

# --- prune ---------------------------------------------------------------------------------------------------------------

# Every build leaves a ~125 MB archive + zip; the release is on GitHub, so only this build's dir stays (a failed or notary-timed-out run keeps its dir for
# RESUME_BUILD until the next success). Without this `~/.iris` grew past its disk-budget cap.
find "$PWD/.artifacts/mac-release" -mindepth 1 -maxdepth 1 -type d -not -name "$BUILD" -exec rm -rf {} + 2>/dev/null || true
