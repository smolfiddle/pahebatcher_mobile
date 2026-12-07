#!/usr/bin/env bash
# Copies a Flutter APK to an official, versioned filename.
# Usage: tool/package_apk.sh [debug|release] [arm64|armv7]
set -euo pipefail

variant="${1:-debug}"
arch="${2:-arm64}"
case "$variant" in
  debug) source_apk="build/app/outputs/flutter-apk/app-debug.apk" ;;
  release) source_apk="build/app/outputs/flutter-apk/app-release.apk" ;;
  *) echo "usage: $0 [debug|release] [arm64|armv7]" >&2; exit 2 ;;
esac

[[ -f "$source_apk" ]] || {
  echo "missing $source_apk; build it first" >&2
  exit 1
}

version="$(awk '/^version:/{print $2}' pubspec.yaml | cut -d+ -f1)"
[[ -n "$version" ]] || { echo "could not read version from pubspec.yaml" >&2; exit 1; }

mkdir -p dist
# The release APK drops the "-release" suffix so the file to install is the
# obvious one next to the developer "-debug" build (user confusion report,
# 2026-12-07). Releases before this change used the "-release" suffix.
if [[ "$variant" == "release" ]]; then
  out="dist/PaheBatcher-Mobile-v${version}-${arch}.apk"
else
  out="dist/PaheBatcher-Mobile-v${version}-${arch}-${variant}.apk"
fi
cp "$source_apk" "$out"
sha256sum "$out" > "$out.sha256"
echo "$out"
