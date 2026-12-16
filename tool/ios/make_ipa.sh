#!/usr/bin/env bash
# Package an unsigned Flutter iOS build into an IPA the iPhone 7 can install.
#
#   tool/ios/make_ipa.sh <Runner.app> <out.ipa> [max_ios_version]
#
# The iPhone 7 stops at iOS 15.8.5 and has an arm64 CPU, so the build is only
# usable when every Mach-O inside the bundle declares an iOS version at or
# below the limit and carries the arm64 slice alone. Nested bundles (app
# extensions) are checked through their MinimumOSVersion, which is what the
# installer reads before it copies anything to the device.
#
# Exits non-zero and names the offending binary when the build would not
# install, instead of shipping an IPA that fails on the phone.
#
# macOS runners ship Bash 3.2. Keep this script compatible with that version.

set -euo pipefail

APP="${1:-}"
OUTPUT="${2:-}"
MAX_IOS="${3:-15.0}"

usage() {
  cat <<'EOF'
Usage: make_ipa.sh <Runner.app> <out.ipa> [max_ios_version]

Builds an unsigned IPA from a `flutter build ios --release --no-codesign`
bundle, after checking that every binary accepts max_ios_version (default
15.0) and ships arm64 only.
EOF
}

if [ -z "$APP" ] || [ -z "$OUTPUT" ]; then
  usage >&2
  exit 2
fi

if [ ! -d "$APP" ]; then
  echo "error: $APP is not a directory" >&2
  exit 2
fi

for tool in file lipo vtool plutil zip; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "error: $tool is required (macOS command line tools)" >&2
    exit 2
  }
done

failures=0
fail() {
  echo "error: $*" >&2
  failures=$((failures + 1))
}

# True when $1 is a higher version than $2.
version_gt() {
  [ "$1" != "$2" ] || return 1
  [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]
}

# Highest `minos` across the load commands of one binary.
binary_min_ios() {
  { vtool -show-build "$1" 2>/dev/null || true; } \
    | awk '$1 == "minos" { print $2 }' \
    | sort -V \
    | tail -n 1
}

echo "Checking $APP against iOS $MAX_IOS, arm64 only"

checked=0
while IFS= read -r binary; do
  [ -n "$binary" ] || continue
  case "$(file -b "$binary" 2>/dev/null)" in
    *Mach-O*) ;;
    *) continue ;;
  esac
  checked=$((checked + 1))
  relative="${binary#"$APP"/}"

  archs="$(lipo -archs "$binary" 2>/dev/null || true)"
  if [ "$archs" != "arm64" ]; then
    fail "$relative has slices '$archs', expected 'arm64'"
  fi

  min_ios="$(binary_min_ios "$binary")"
  if [ -z "$min_ios" ]; then
    fail "$relative has no minimum iOS version"
  elif version_gt "$min_ios" "$MAX_IOS"; then
    fail "$relative needs iOS $min_ios, above $MAX_IOS"
  fi
done < <(find "$APP" -type f)

if [ "$checked" -eq 0 ]; then
  fail "no Mach-O binaries found in $APP"
fi

# The installer reads MinimumOSVersion from every nested bundle. The Mach-O
# check above already covers each nested binary, so a missing key is only
# reported, never fatal.
while IFS= read -r plist; do
  [ -n "$plist" ] || continue
  relative="${plist#"$APP"/}"
  min_ios="$(plutil -extract MinimumOSVersion raw -o - "$plist" 2>/dev/null || true)"
  if [ -z "$min_ios" ]; then
    echo "warning: $relative has no MinimumOSVersion"
  elif version_gt "$min_ios" "$MAX_IOS"; then
    fail "$relative declares MinimumOSVersion $min_ios, above $MAX_IOS"
  fi
done < <(
  echo "$APP/Info.plist"
  find "$APP" -name Info.plist -path "*.appex/*"
)

if [ "$failures" -ne 0 ]; then
  echo "error: $failures check(s) failed, not packaging" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bundle="$(basename "$APP")"
mkdir -p "$work/Payload"
cp -R "$APP" "$work/Payload/$bundle"
# A no-codesign build leaves the Flutter framework signatures behind; a
# developer machine adds the app's own. Both would be stale after the IPA is
# re-signed for a sideload, so drop every nested copy, not just the app's.
find "$work/Payload" -type d -name _CodeSignature -prune -exec rm -rf {} +
find "$work/Payload" -name embedded.mobileprovision -delete

output_dir="$(dirname "$OUTPUT")"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
rm -f "$output_dir/$(basename "$OUTPUT")"
(cd "$work" && zip -qry "$output_dir/$(basename "$OUTPUT")" Payload)

echo "$checked binaries checked"
echo "wrote $output_dir/$(basename "$OUTPUT") ($(du -h "$output_dir/$(basename "$OUTPUT")" | cut -f 1))"
