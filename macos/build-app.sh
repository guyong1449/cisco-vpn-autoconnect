#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "Build this native app on macOS with Xcode Command Line Tools." >&2
    exit 1
fi
destination="$root/dist"
if [[ ${1:-} == --install ]]; then
    destination="$HOME/Applications"
elif [[ $# -gt 0 ]]; then
    echo "Usage: $0 [--install]" >&2
    exit 2
fi
mkdir -p "$destination"
app="$destination/CSO Connect.app"
if [[ -e "$app" ]]; then
    old_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$old_id" != io.github.guyong1449.CSOConnect ]]; then
        echo "Refusing to replace an unrelated application at $app" >&2
        exit 1
    fi
    if /usr/bin/pgrep -f "^$app/Contents/MacOS/CSOConnect( |$)" >/dev/null; then
        echo "Quit CSO Connect first (the VPN itself can stay connected), then run the installer again." >&2
        exit 1
    fi
fi
swift build --package-path "$root" -c release --product CSOConnect
bin="$(swift build --package-path "$root" -c release --show-bin-path)"
staging="$(mktemp -d "$destination/.cso-build.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/CSO Connect.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$bin/CSOConnect" "$bundle/Contents/MacOS/CSOConnect"
cp "$root/Info.plist" "$bundle/Contents/Info.plist"
chmod 755 "$bundle/Contents/MacOS/CSOConnect"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
if [[ -e "$app" ]]; then
    backup="$destination/.CSO-Connect.previous.$(date +%Y%m%d%H%M%S).app"
    mv "$app" "$backup"
    if ! mv "$bundle" "$app"; then mv "$backup" "$app"; exit 1; fi
    echo "Previous application retained at $backup"
else
    mv "$bundle" "$app"
fi
printf 'Built: %s\n' "$app"
if [[ ${1:-} == --install ]]; then /usr/bin/open "$app"; fi
