#!/usr/bin/env bash
# Validates an IPA: archive integrity, Payload layout, bundle id, device (not simulator)
# executable, architectures and code-signature state. Exit != 0 on any structural problem.
set -euo pipefail
IPA="$1"; EXPECTED_ID="$2"; MODE="${3:-unsigned}"   # unsigned | signed
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
fail() { echo "❌ $*"; echo "- ❌ $*" >> "$SUMMARY"; exit 1; }
ok()   { echo "✅ $*"; echo "- ✅ $*" >> "$SUMMARY"; }
note() { echo "ℹ️  $*"; echo "- ℹ️ $*" >> "$SUMMARY"; }

echo "### IPA validation" >> "$SUMMARY"
[ -f "$IPA" ] || fail "IPA not found: $IPA"
ok "file exists ($(du -h "$IPA" | cut -f1))"
unzip -tq "$IPA" >/dev/null || fail "zip archive is corrupted"
ok "zip archive integrity OK"
TMP="$(mktemp -d)"; unzip -q "$IPA" -d "$TMP"
APP="$(find "$TMP/Payload" -maxdepth 1 -name '*.app' -type d | head -1)"
[ -n "$APP" ] || fail "Payload/*.app missing"
ok "Payload/$(basename "$APP") present"
PL="$APP/Info.plist"
[ -f "$PL" ] || fail "Info.plist missing"
BID="$(plutil -extract CFBundleIdentifier raw -o - "$PL")"
[ "$BID" = "$EXPECTED_ID" ] || fail "bundle id $BID != $EXPECTED_ID"
ok "bundle identifier $BID"
EXE="$(plutil -extract CFBundleExecutable raw -o - "$PL")"
[ -f "$APP/$EXE" ] || fail "executable $EXE missing"
INFO="$(file "$APP/$EXE")"
echo "$INFO" | grep -q "Mach-O 64-bit executable arm64" || fail "executable is not arm64 Mach-O: $INFO"
ok "executable $EXE is Mach-O arm64"
# platform 2 = iOS device, 7 = iOS simulator
PLAT="$(otool -l "$APP/$EXE" | awk '/LC_BUILD_VERSION/{f=1} f&&/platform/{print $2; exit}')"
[ "$PLAT" = "2" ] || fail "binary platform is $PLAT (expected 2 = iOS device)"
ok "built for iOS devices (LC_BUILD_VERSION platform 2), min OS $(plutil -extract MinimumOSVersion raw -o - "$PL")"
VER="$(plutil -extract CFBundleShortVersionString raw -o - "$PL") ($(plutil -extract CFBundleVersion raw -o - "$PL"))"
ok "version $VER"
[ -f "$APP/Assets.car" ] && ok "compiled asset catalog (app icon) present" || note "Assets.car missing"
if [ "$MODE" = "signed" ]; then
  codesign --verify --deep --strict "$APP" || fail "code signature invalid"
  [ -f "$APP/embedded.mobileprovision" ] || fail "embedded.mobileprovision missing"
  ok "code signature valid ($(codesign -dv "$APP" 2>&1 | grep -E '^Authority' | head -1))"
else
  if codesign -dv "$APP" >/dev/null 2>&1; then note "app carries a signature"; else note "UNSIGNED build – install with a sideloading tool that signs it with your Apple ID (AltStore, Sideloadly, etc.)"; fi
fi
rm -rf "$TMP"
echo "IPA OK"
