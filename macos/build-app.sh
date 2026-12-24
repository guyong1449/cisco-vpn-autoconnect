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
app="$destination/Cisco Auto Connect.app"
legacy="$destination/CSO Connect.app"
for existing in "$app" "$legacy"; do
    if [[ -e "$existing" ]]; then
        old_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$existing/Contents/Info.plist" 2>/dev/null || true)"
        if [[ "$old_id" != io.github.guyong1449.CSOConnect ]]; then
            echo "Refusing to replace an unrelated application at $existing" >&2
            exit 1
        fi
        if /usr/bin/pgrep -f "^$existing/Contents/MacOS/CSOConnect( |$)" >/dev/null; then
            echo "Quit the menu-bar companion first (the VPN itself can stay connected), then run the installer again." >&2
            exit 1
        fi
    fi
done
swift build --package-path "$root" -c release --product CSOConnect
bin="$(swift build --package-path "$root" -c release --show-bin-path)"
staging="$(mktemp -d "$destination/.cso-build.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/Cisco Auto Connect.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$bin/CSOConnect" "$bundle/Contents/MacOS/CSOConnect"
cp "$root/Info.plist" "$bundle/Contents/Info.plist"
chmod 755 "$bundle/Contents/MacOS/CSOConnect"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
backup_dir=""
if [[ -e "$app" || -e "$legacy" ]]; then
    # Keep the previous bundles outside the visible Applications list without
    # touching their shared login Keychain or preferences.
    backup_dir="$(mktemp -d "$destination/.cisco-auto-connect-backup.XXXXXX")"
    if [[ -e "$app" ]]; then mv "$app" "$backup_dir/current.bundle"; fi
    if [[ -e "$legacy" ]] && ! mv "$legacy" "$backup_dir/legacy.bundle"; then
        if [[ -e "$backup_dir/current.bundle" ]]; then mv "$backup_dir/current.bundle" "$app"; fi
        exit 1
    fi
fi
if ! mv "$bundle" "$app"; then
    if [[ -n "$backup_dir" ]]; then
        if [[ -e "$backup_dir/current.bundle" ]]; then mv "$backup_dir/current.bundle" "$app"; fi
        if [[ -e "$backup_dir/legacy.bundle" ]]; then mv "$backup_dir/legacy.bundle" "$legacy"; fi
    fi
    exit 1
fi
if [[ -n "$backup_dir" ]]; then echo "Previous application retained at $backup_dir"; fi
printf 'Built: %s\n' "$app"
if [[ ${1:-} == --install ]]; then /usr/bin/open "$app"; fi
