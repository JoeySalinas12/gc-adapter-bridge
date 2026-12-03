#!/usr/bin/env bash
# Builds a signed, notarized GCAdapterBridge.app and DMG, then runs the release checks.
#
#   scripts/release.sh            full release (needs a "Developer ID Application"
#                                 certificate and the "gcab-notary" keychain profile)
#   scripts/release.sh --dry-run  ad hoc signed, no notarization: exercises the archive,
#                                 DMG and checks without any credentials
#
# Run the full release from Terminal.app: macOS asks there before codesign may use the
# signing key. From a background process it fails with errSecInternalComponent instead.
#
# Credentials never pass through this script: notarytool reads them from the keychain
# profile, which the developer creates themselves (see PLAN.md, Phase 7).
# Output goes to .build/release/; the check results to results/release-checks.txt.
set -euo pipefail

cd "$(dirname "$0")/.."

DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

NOTARY_PROFILE="gcab-notary"
TEAM_ID="9V2999T4R5"
APP_NAME="GCAdapterBridge"
VERSION="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)"
# The dry run has its own folder: it empties its output folder first, and must never
# delete a real release that is still waiting on Apple.
OUT=".build/release"
[[ $DRY_RUN == 1 ]] && OUT=".build/release-dry-run"
ARCHIVE="$OUT/$APP_NAME.xcarchive"
EXPORT="$OUT/export"
APP="$EXPORT/$APP_NAME.app"
ZIP="$OUT/$APP_NAME-$VERSION.zip"
DMG="$OUT/$APP_NAME-$VERSION.dmg"
CHECKS="results/release-checks.txt"
[[ $DRY_RUN == 1 ]] && CHECKS="results/release-dry-run-checks.txt"
# The only entitlement a release may carry. In particular never
# com.apple.developer.hid.virtual.device (that is the Release-Entitled configuration).
EXPECTED_ENTITLEMENTS="com.apple.security.device.usb"

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nRELEASE FAILED: %s\n' "$*" >&2; exit 1; }

step "Release $VERSION ($([[ $DRY_RUN == 1 ]] && echo "dry run, ad hoc" || echo "Developer ID"))"
mkdir -p "$OUT" results
# Start from a clean output folder (only ever this script's own folder under .build).
find "$OUT" -mindepth 1 -maxdepth 1 -exec rm -rf {} +

IDENTITY="-"
if [[ $DRY_RUN == 0 ]]; then
  # Pick the certificate by its SHA-1 fingerprint (public; no key material is read), so a
  # duplicate certificate with the same name cannot make signing ambiguous.
  IDENTITY="$(security find-identity -v -p codesigning \
    | sed -n "s/^ *[0-9]*) \([0-9A-F]\{40\}\) \"Developer ID Application: .*($TEAM_ID)\"/\1/p" \
    | head -1)"
  [[ -n "$IDENTITY" ]] \
    || fail "no 'Developer ID Application' certificate for team $TEAM_ID in the keychain"
fi

step "Generate project and archive"
xcodegen generate --quiet
# Archive signed ad hoc; the app is re-signed below with the chosen identity. It is one
# self-contained binary (the Swift package is linked statically), so one codesign covers it.
xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
  -archivePath "$ARCHIVE" -quiet archive \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= "OTHER_CODE_SIGN_FLAGS=--options=runtime"

step "Sign"
mkdir -p "$EXPORT"
ditto "$ARCHIVE/Products/Applications/$APP_NAME.app" "$APP"
[[ -z "$(ls -A "$APP/Contents/Frameworks" 2>/dev/null)" ]] \
  || fail "the app now embeds frameworks; sign them first (inside-out) before shipping"
TIMESTAMP=(--timestamp)
[[ $DRY_RUN == 1 ]] && TIMESTAMP=()
KEY_HINT="codesign could not use the signing key (errSecInternalComponent means macOS could not ask you: run this from Terminal.app and choose Always Allow)"
codesign --force --sign "$IDENTITY" --options runtime ${TIMESTAMP[@]+"${TIMESTAMP[@]}"} \
  --entitlements App/GCAdapterBridge.entitlements "$APP" || fail "$KEY_HINT"

notarize() {  # $1 = file to submit
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait \
    | tee "$OUT/notary-$(basename "$1").log"
  grep -q "status: Accepted" "$OUT/notary-$(basename "$1").log" \
    || fail "notarization of $(basename "$1") was not accepted (see $OUT/notary-$(basename "$1").log)"
}

if [[ $DRY_RUN == 0 ]]; then
  step "Notarize the app"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
fi

step "Build DMG"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "GameCube Adapter Bridge" -srcfolder "$STAGE" -ov \
  -format UDZO "$DMG"

if [[ $DRY_RUN == 0 ]]; then
  step "Sign and notarize the DMG"
  codesign --sign "$IDENTITY" --timestamp "$DMG" || fail "$KEY_HINT"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
fi

BUILT_VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
[[ "$BUILT_VERSION" == "$VERSION" ]] || fail "app says version $BUILT_VERSION, project.yml says $VERSION"

step "Release checks"
: >"$CHECKS"
status=0
record() {  # $1 = name, $2 = pass|fail|expected-fail, rest = output
  local name="$1" result="$2"
  shift 2
  printf '[%s] %s\n%s\n\n' "$result" "$name" "$*" | tee -a "$CHECKS"
  [[ "$result" == fail ]] && status=1
  return 0
}

# 1. Signature is valid, deep and strict.
if out="$(codesign --verify --deep --strict --verbose=2 "$APP" 2>&1)"; then
  record "codesign --verify --deep --strict" pass "$out"
else
  record "codesign --verify --deep --strict" fail "$out"
fi

# 2. Gatekeeper accepts it as notarized Developer ID.
out="$(spctl --assess --type execute --verbose "$APP" 2>&1 || true)"
if grep -q "accepted" <<<"$out" && grep -q "source=Notarized Developer ID" <<<"$out"; then
  record "spctl --assess (Notarized Developer ID)" pass "$out"
elif [[ $DRY_RUN == 1 ]]; then
  record "spctl --assess (Notarized Developer ID)" expected-fail "$out (dry run is not notarized)"
else
  record "spctl --assess (Notarized Developer ID)" fail "$out"
fi

# 3. Exactly the expected entitlements, and the hardened runtime.
ents="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null \
  | plutil -convert json -o - - 2>/dev/null \
  | /usr/bin/python3 -c 'import json,sys; print(" ".join(sorted(json.load(sys.stdin))))' || true)"
flags="$(codesign -dv "$APP" 2>&1 | grep -o 'flags=[^ ]*' || true)"
if [[ "$ents" == "$EXPECTED_ENTITLEMENTS" ]] && grep -q runtime <<<"$flags"; then
  record "entitlements and hardened runtime" pass "entitlements: $ents; $flags"
else
  record "entitlements and hardened runtime" fail \
    "entitlements: '$ents' (expected '$EXPECTED_ENTITLEMENTS'); $flags"
fi

if [[ $DRY_RUN == 0 ]]; then
  out="$(spctl --assess --type open --context context:primary-signature --verbose "$DMG" 2>&1 || true)"
  if grep -q "accepted" <<<"$out"; then
    record "spctl --assess DMG" pass "$out"
  else
    record "spctl --assess DMG" fail "$out"
  fi
fi

step "Artifacts"
ls -lh "$DMG"
echo "Checks: $CHECKS"
[[ $status == 0 ]] || fail "one or more release checks failed"
echo "Release $VERSION OK"
