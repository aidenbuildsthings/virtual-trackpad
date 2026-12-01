#!/bin/bash
set -euo pipefail

release="v1.4.0"
repository="aidenbuildsthings/virtual-trackpad"
bundle_id="local.vtp.virtual-trackpad"

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

case "${1:-}" in
    -h|--help)
        printf '%s\n' 'Installs Virtual Trackpad and the vtp command for your macOS user.' \
            'Requires macOS 13 or later and the Xcode Command Line Tools.'
        exit 0
        ;;
esac
[[ $# -eq 0 ]] || fail 'Usage: bash install.sh'
[[ "$(uname -s)" == Darwin ]] || fail 'Virtual Trackpad requires macOS.'
os_version="$(/usr/bin/sw_vers -productVersion)"
[[ "${os_version%%.*}" -ge 13 ]] || fail 'Virtual Trackpad requires macOS 13 or later.'
/usr/bin/xcode-select -p >/dev/null 2>&1 && /usr/bin/xcrun --find swiftc >/dev/null 2>&1 ||
    fail 'Run xcode-select --install, finish installing the tools, then rerun this installer.'

install_root="${VTP_INSTALL_ROOT:-$HOME}"
[[ "$install_root" = /* ]] || fail 'VTP_INSTALL_ROOT must be an absolute path.'
apps_dir="$install_root/Applications"
bin_dir="$install_root/.local/bin"
app="$apps_dir/Virtual Trackpad.app"
launcher="$bin_dir/vtp"
source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
temp_dir="$(mktemp -d "${TMPDIR:-/tmp}/vtp-install.XXXXXXXX")"
lock=""
launcher_temp=""
replaced=false
committed=false

cleanup() {
    if [[ "$committed" != true && "$replaced" == true && -e "$app" ]]; then
        /bin/mv -- "$app" "$lock/failed"
    fi
    if [[ "$committed" != true && -n "$lock" && -e "$lock/previous" ]]; then
        if ! /bin/mv -- "$lock/previous" "$app"; then
            printf 'Previous installation saved at %s\n' "$lock/previous" >&2
            lock=""
        fi
    fi
    if [[ -n "$launcher_temp" ]]; then /bin/rm -f -- "$launcher_temp"; fi
    if [[ -n "$lock" ]]; then /bin/rm -rf -- "$lock"; fi
    /bin/rm -rf -- "$temp_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ! -f "$source_dir/Info.plist" || ! -d "$source_dir/Sources" || ! -x "$source_dir/build" ]]; then
    printf 'Downloading Virtual Trackpad %s source…\n' "$release"
    /usr/bin/curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        "https://codeload.github.com/$repository/tar.gz/refs/tags/$release" -o "$temp_dir/source.tar.gz"
    source_dir="$temp_dir/source"
    /bin/mkdir "$source_dir"
    /usr/bin/tar -xzf "$temp_dir/source.tar.gz" -C "$source_dir" --strip-components=1
fi

bundle_value() {
    /usr/libexec/PlistBuddy -c "Print $1" "$2" 2>/dev/null
}

[[ "$(bundle_value CFBundleIdentifier "$source_dir/Info.plist")" == "$bundle_id" && -x "$source_dir/vtp" ]] ||
    fail 'The Virtual Trackpad source is incomplete.'
new_build="$(bundle_value CFBundleVersion "$source_dir/Info.plist")"
[[ "$new_build" =~ ^[0-9]+$ ]] || fail 'The release build number is invalid.'

/bin/mkdir -p -- "$apps_dir" "$bin_dir"
lock_path="$apps_dir/.virtual-trackpad-install"
/bin/mkdir -- "$lock_path" 2>/dev/null || fail "Another install is using $lock_path."
lock="$lock_path"

if [[ -e "$launcher" || -L "$launcher" ]]; then
    /usr/bin/cmp -s "$source_dir/vtp" "$launcher" ||
        fail "A different command exists at $launcher. Move it aside before installing."
else
    launcher_temp="$(mktemp "$bin_dir/.vtp.XXXXXXXX")"
    /usr/bin/install -m 755 "$source_dir/vtp" "$launcher_temp"
fi

needs_build=true
if [[ -e "$app" || -L "$app" ]]; then
    [[ ! -L "$app" && "$(bundle_value CFBundleIdentifier "$app/Contents/Info.plist")" == "$bundle_id" ]] ||
        fail "A different app exists at $app."
    installed_build="$(bundle_value CFBundleVersion "$app/Contents/Info.plist" || true)"
    if [[ "$installed_build" =~ ^[0-9]+$ && "$installed_build" -gt "$new_build" ]]; then
        fail 'A newer version of Virtual Trackpad is already installed.'
    fi
    if [[ "$installed_build" == "$new_build" ]] && /usr/bin/codesign --verify --strict "$app" 2>/dev/null; then
        needs_build=false
    fi
fi

if [[ "$needs_build" == true ]]; then
    if [[ -e "$app" ]] && /usr/bin/pgrep -x VirtualTrackpad >/dev/null 2>&1; then
        fail 'Quit Virtual Trackpad, then rerun the installer.'
    fi
    printf '%s\n' 'Building Virtual Trackpad on this Mac…'
    "$source_dir/build"
    /usr/bin/ditto -x -k "$source_dir/Virtual Trackpad.zip" "$lock"
    staged_app="$lock/Virtual Trackpad.app"
    /usr/bin/codesign --verify --strict "$staged_app"
    if [[ -e "$app" ]]; then /bin/mv -- "$app" "$lock/previous"; fi
    /bin/mv -- "$staged_app" "$app"
    replaced=true
    /usr/bin/codesign --verify --strict "$app"
fi

if [[ -n "$launcher_temp" ]]; then
    /bin/mv -n -- "$launcher_temp" "$launcher"
    /usr/bin/cmp -s "$source_dir/vtp" "$launcher" || fail "Could not install $launcher."
fi
committed=true

printf 'Installed %s\n' "$app"
if [[ "$(command -v vtp || true)" == "$launcher" ]]; then
    printf '%s\n' 'Run vtp to start Virtual Trackpad.'
else
    printf 'Start Virtual Trackpad with: "%s"\n' "$launcher"
fi
