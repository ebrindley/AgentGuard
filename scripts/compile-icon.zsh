#!/bin/zsh
# usage: scripts/compile-icon.zsh RESOURCES_DIR PARTIAL_PLIST
# Compiles app/Resources/AppIcon.icon (an Icon Composer document) with actool
# from Xcode 26 into RESOURCES_DIR/Assets.car, and writes PARTIAL_PLIST with
# CFBundleIconName only. The legacy AppIcon.icns that actool also emits is
# dropped: macOS 15 keeps the existing icns named by CFBundleIconFile.
# Exit 0 compiled, 2 usage, 3 actool is not available (Command Line Tools
# only), 1 any other failure. Nothing is written to RESOURCES_DIR or
# PARTIAL_PLIST unless the compile produced the catalog.
emulate -L zsh
setopt err_exit no_unset pipe_fail

(( $# == 2 )) || { print -ru2 -- "usage: ${0:t} RESOURCES_DIR PARTIAL_PLIST"; exit 2 }
local resources=$1 partial_out=$2
local icon=${0:A:h:h}/app/Resources/AppIcon.icon
[[ -f $icon/icon.json ]] || { print -ru2 -- "compile-icon: $icon/icon.json is missing"; exit 1 }
[[ -d $resources ]] || { print -ru2 -- "compile-icon: $resources is not a folder"; exit 1 }

/usr/bin/xcrun --find actool >/dev/null 2>&1 || {
  print -ru2 -- "compile-icon: actool is not available (needs Xcode 26); skipping the Icon Composer icon"
  exit 3
}

# Only actool 26 (Xcode 26) compiles .icon documents; an older one, for example
# with Xcode 16 selected, cannot, and is treated as unavailable. A version that
# cannot be read counts as too old.
local version
version=$(/usr/bin/xcrun actool --version 2>/dev/null |
  /usr/bin/sed -n '/short-bundle-version/{n;s/.*<string>\([0-9]*\).*/\1/p;}' | /usr/bin/head -n 1) || version=
[[ $version == <-> ]] && (( version >= 26 )) || {
  print -ru2 -- "compile-icon: actool ${version:-of unknown version} cannot compile .icon documents (needs 26 or later); skipping the Icon Composer icon"
  exit 3
}

local tmp
tmp=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/agentguard-icon.XXXXXX") || exit 1
trap '/bin/rm -rf -- "$tmp"' EXIT

# actool exits 0 even when it compiles nothing, so the outputs are checked.
/usr/bin/xcrun actool "$icon" \
  --compile "$tmp" \
  --platform macosx \
  --target-device mac \
  --minimum-deployment-target 15.0 \
  --app-icon AppIcon \
  --output-partial-info-plist "$tmp/actool.plist" >"$tmp/actool.log" 2>&1 || {
  /bin/cat -- "$tmp/actool.log" >&2
  print -ru2 -- "compile-icon: actool failed"
  exit 1
}
[[ -s $tmp/Assets.car ]] || {
  /bin/cat -- "$tmp/actool.log" >&2
  print -ru2 -- "compile-icon: actool produced no Assets.car"
  exit 1
}
[[ $(/usr/bin/plutil -extract CFBundleIconName raw -o - -- "$tmp/actool.plist" 2>/dev/null) == AppIcon ]] || {
  print -ru2 -- "compile-icon: actool did not name the AppIcon catalog entry"
  exit 1
}

/usr/bin/plutil -create xml1 "$tmp/partial.plist"
/usr/bin/plutil -insert CFBundleIconName -string AppIcon "$tmp/partial.plist"
/bin/cp -- "$tmp/Assets.car" "$resources/.Assets.car.$$"
/bin/mv -f -- "$resources/.Assets.car.$$" "$resources/Assets.car"
/bin/cp -- "$tmp/partial.plist" "$partial_out"
