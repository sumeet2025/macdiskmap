#!/usr/bin/env bash
# Build a MacDiskMap GitHub Release on a Mac with Xcode.
# Default: an ad-hoc (unsigned) app plus a DMG and a zip. People open it with
# Open Anyway. If DEVELOPER_ID and NOTARY_PROFILE are set, the script signs
# with a Developer ID, notarizes, and staples instead.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/release.sh <version> [options]

  <version>        Marketing version, such as 0.2.0 or v0.2.0.
                   The git tag is always v<version>.

Options:
  --repo OWNER/NAME   GitHub repo to publish to (default: the origin remote).
                      Use this to upload to a public releases repo later.
  --build NUMBER      CFBundleVersion / CURRENT_PROJECT_VERSION
                      (default: the number of commits on this branch).
  --dry-run           Build the DMG, zip and checksums, but do not tag,
                      push or create the GitHub Release.
  --skip-tests        Skip running `swift test` for MacDiskMapKit before building.
  -h, --help          Show this help.

The tree must be clean. The script overrides MARKETING_VERSION and
CURRENT_PROJECT_VERSION at build time, so project.yml is left alone.

Unsigned (default):
  CODE_SIGN_IDENTITY=- so the build does not need Config/Local.xcconfig
  or a Personal Team certificate. The app is then ad-hoc signed.

Signed (later, paid Apple Developer Program):
  export DEVELOPER_ID="Developer ID Application: … (TEAMID)"
  export NOTARY_PROFILE="your-notarytool-keychain-profile"
  scripts/release.sh 0.2.0
EOF
}

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required tool: $1"
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION_ARG=""
REPO=""
DRY_RUN=0
SKIP_TESTS=0
BUILD_NUMBER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --repo)
      [[ $# -ge 2 ]] || die "--repo needs OWNER/NAME"
      REPO="$2"
      shift 2
      ;;
    --build)
      [[ $# -ge 2 ]] || die "--build needs a number"
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "Unknown option: $1"
      ;;
    *)
      if [[ -n "$VERSION_ARG" ]]; then
        die "Unexpected extra argument: $1"
      fi
      VERSION_ARG="$1"
      shift
      ;;
  esac
done

[[ -n "$VERSION_ARG" ]] || { usage >&2; die "a version is required"; }

# Allow a leading v; the tag is always vX.Y.Z.
VERSION="${VERSION_ARG#v}"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}([.-][A-Za-z0-9.]+)?$ ]] \
  || die "version must look like 0.2.0 (got '$VERSION_ARG')"
TAG="v$VERSION"

if [[ "$(uname -s)" != "Darwin" ]]; then
  die "This script has to run on a Mac with Xcode installed (found $(uname -s))."
fi

need_cmd xcodebuild
need_cmd codesign
need_cmd hdiutil
need_cmd ditto
need_cmd shasum
need_cmd git
need_cmd lipo
if [[ "$SKIP_TESTS" -eq 0 ]]; then
  need_cmd swift
fi
if [[ -z "${BUILD_NUMBER}" ]]; then
  need_cmd git
fi

if [[ -n "$(git status --porcelain)" ]]; then
  git status --porcelain
  die "The git tree is not clean. Commit or stash, then run this again."
fi

if [[ -z "$REPO" ]]; then
  origin="$(git remote get-url origin 2>/dev/null || true)"
  [[ -n "$origin" ]] || die "No origin remote; pass --repo OWNER/NAME."
  # git@github.com:owner/repo.git  or  https://github.com/owner/repo.git
  REPO="$(printf '%s\n' "$origin" | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')"
  [[ "$REPO" == */* ]] || die "Could not parse origin URL '$origin'; pass --repo OWNER/NAME."
fi

if [[ -z "$BUILD_NUMBER" ]]; then
  BUILD_NUMBER="$(git rev-list --count HEAD)"
fi

SIGNED=0
if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  SIGNED=1
  need_cmd xcrun
  log "Developer ID signing and notarization are enabled."
elif [[ -n "${DEVELOPER_ID:-}" || -n "${NOTARY_PROFILE:-}" ]]; then
  die "Set both DEVELOPER_ID and NOTARY_PROFILE, or neither. See docs/RELEASING.md."
fi

if [[ "$DRY_RUN" -eq 0 ]]; then
  need_cmd gh
  if ! gh auth status >/dev/null 2>&1; then
    die "gh is not logged in. Run gh auth login, or pass --dry-run to build without uploading."
  fi
  if git rev-parse "$TAG" >/dev/null 2>&1; then
    die "Tag $TAG already exists. Choose a new version, or delete the tag if that was a mistake."
  fi
fi

APP_NAME="MacDiskMap"
SCHEME="MacDiskMap"
PROJECT="$ROOT/MacDiskMap.xcodeproj"
ENTITLEMENTS="$ROOT/App/MacDiskMap.entitlements"
OUT="$ROOT/build/release/$VERSION"
STAGE="$OUT/dmg"
APP="$OUT/$APP_NAME.app"
DMG="$OUT/$APP_NAME-$VERSION.dmg"
ZIP="$OUT/$APP_NAME-$VERSION.zip"
SUMS="$OUT/SHA256SUMS.txt"
NOTES="$OUT/release-notes.md"
DERIVED="$OUT/DerivedData"
PRODUCTS="$DERIVED/Build/Products/Release/$APP_NAME.app"

[[ -d "$PROJECT" ]] || die "Missing $PROJECT"
[[ -f "$ENTITLEMENTS" ]] || die "Missing $ENTITLEMENTS"

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  log "Running MacDiskMapKit tests"
  swift test --package-path "$ROOT/MacDiskMapKit"
else
  log "Skipping MacDiskMapKit tests (--skip-tests)"
fi

rm -rf "$OUT"
mkdir -p "$STAGE" "$DERIVED"

log "Building $APP_NAME $VERSION (build $BUILD_NUMBER), universal arm64 + x86_64"
# Command-line settings override Config/Local.xcconfig, including DEVELOPMENT_TEAM,
# so a Personal Team or a missing Local.xcconfig can't break the Release build.
# CODE_SIGN_IDENTITY=- is an ad-hoc signature; we re-sign after the copy.
set +e
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED" \
  ARCHS='arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY='-' \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  DEVELOPMENT_TEAM= \
  build
XCODE_STATUS=$?
set -e
if [[ "$XCODE_STATUS" -ne 0 ]]; then
  die "xcodebuild failed (exit $XCODE_STATUS). Fix the errors above and try again."
fi

[[ -d "$PRODUCTS" ]] || die "xcodebuild finished but $PRODUCTS is missing."

log "Copying the app to $APP"
ditto "$PRODUCTS" "$APP"

BINARY="$APP/Contents/MacOS/$APP_NAME"
[[ -f "$BINARY" ]] || die "Missing app binary $BINARY"
ARCHS_BUILT="$(lipo -info "$BINARY" 2>/dev/null || true)"
log "Binary architectures: $ARCHS_BUILT"
if ! printf '%s' "$ARCHS_BUILT" | grep -q 'arm64'; then
  echo "warning: the binary does not list arm64; Apple Silicon Macs may not run this build." >&2
fi
if ! printf '%s' "$ARCHS_BUILT" | grep -q 'x86_64'; then
  echo "warning: the binary does not list x86_64; Intel Macs may not run this build." >&2
fi

# Drop any quarantine xcodebuild may have set on the copy.
if command -v xattr >/dev/null 2>&1; then
  xattr -cr "$APP" || true
fi

if [[ "$SIGNED" -eq 1 ]]; then
  log "Signing with Developer ID and notarizing"
  codesign --force --deep --sign "$DEVELOPER_ID" \
    --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --timestamp \
    "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  NOTARY_ZIP="$OUT/$APP_NAME-notarize.zip"
  ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
  xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$NOTARY_ZIP"
else
  # Ad-hoc sign with the entitlements, but without the hardened runtime
  # (--options runtime). Hardened Runtime is for Developer ID / notarization
  # and can block USB or launch on an unsigned build.
  log "Ad-hoc signing (unsigned release)"
  codesign --force --deep -s - --entitlements "$ENTITLEMENTS" "$APP"
  codesign --verify --verbose=2 "$APP" || die "Ad-hoc codesign verification failed."
fi

log "codesign details:"
codesign -dv --verbose=2 "$APP" 2>&1 || true

log "Gatekeeper assessment (unsigned builds are expected to be rejected):"
set +e
SPCTL_OUT="$(spctl -a -vv "$APP" 2>&1)"
SPCTL_STATUS=$?
set -e
printf '%s\n' "$SPCTL_OUT"
if [[ "$SIGNED" -eq 1 ]]; then
  if [[ "$SPCTL_STATUS" -ne 0 ]]; then
    die "Gatekeeper rejected a signed, notarized build."
  fi
else
  log "Gatekeeper rejected the app, as expected for an unsigned build."
fi

log "Creating DMG and zip"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
# UDZO is a compressed read-only image; HFS+ opens on older macOS too.
hdiutil create \
  -volname "MacDiskMap $VERSION" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  -fs HFS+ \
  "$DMG"
if [[ "$SIGNED" -eq 1 ]]; then
  xcrun stapler staple "$DMG" || echo "warning: could not staple the DMG; the app inside is already stapled." >&2
fi
ditto -c -k --keepParent "$APP" "$ZIP"

(
  cd "$OUT"
  shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > "$(basename "$SUMS")"
)
log "Checksums:"
cat "$SUMS"

PREV_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
{
  cat <<EOF
# MacDiskMap $VERSION

macOS 14 or later, Apple Silicon and Intel.

EOF
  if [[ "$SIGNED" -eq 1 ]]; then
    cat <<'EOF'
This build is signed with a Developer ID and notarized by Apple. Open the DMG and drag MacDiskMap to Applications.

EOF
  else
    cat <<'EOF'
This is an unsigned build of a free indie app (every feature, no App Store sandbox). macOS will warn on first launch:

1. Open the DMG and drag MacDiskMap to Applications.
2. On macOS 15 or later: open the app, then go to System Settings → Privacy & Security and click Open Anyway.
3. On macOS 14 or earlier: right-click the app, choose Open, and confirm.
4. Or in Terminal: `xattr -dr com.apple.quarantine /Applications/MacDiskMap.app`

For a complete scan of the startup disk, grant Full Disk Access in System Settings → Privacy & Security → Full Disk Access.

EOF
  fi
  cat <<EOF
SHA-256 (also in SHA256SUMS.txt):

\`\`\`
$(cat "$SUMS")
\`\`\`

## Changes

EOF
  if [[ -n "$PREV_TAG" ]]; then
    echo "Since $PREV_TAG:"
    echo
    git log --no-merges --pretty=format:'- %s' "${PREV_TAG}..HEAD"
    echo
  else
    git log --no-merges --pretty=format:'- %s'
    echo
  fi
} > "$NOTES"

log "Release notes written to $NOTES"

if [[ "$DRY_RUN" -eq 1 ]]; then
  log "Dry run: leaving artifacts in $OUT (no tag, no upload)."
  log "Would publish to $REPO as $TAG"
  exit 0
fi

log "Tagging $TAG and pushing"
git tag -a "$TAG" -m "MacDiskMap $VERSION"
git push origin "$TAG"

log "Creating GitHub Release $TAG on $REPO"
gh release create "$TAG" \
  --repo "$REPO" \
  --title "MacDiskMap $VERSION" \
  --notes-file "$NOTES" \
  "$DMG" "$ZIP" "$SUMS"

log "Done. Release: https://github.com/$REPO/releases/tag/$TAG"
