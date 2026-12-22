#!/bin/zsh
# usage: scripts/build-app.zsh [--dev] [--version V] [--team-id ID] [--identity NAME] [--out DIR]
# Builds DIR/Agent Guard.app (default DIR: dist/; written only after the app is
# signed and verified) with the Command Line Tools only:
# the Swift package in app/, the engine payload from scripts/release.sh, the
# Info.plist keys docs/APP.md lists, and a hardened-runtime signature with
# profiles/opencode/assets/AgentGuard.entitlements. The signature is ad hoc unless
# --identity names a signing identity.
# Without --dev the checkout must be clean (release.sh checks) and the version
# comes from scripts/next-version unless --version is given. --dev builds 0.0.0
# and may use a dirty tree; such an app is not for publishing.
# --team-id sets Info.plist AGTeamIdentifier, the Team ID that self-updates must
# be signed by. An empty value (the default) makes the app update the engine only.
emulate -L zsh
setopt err_exit no_unset pipe_fail extended_glob

usage() { print -u2 'usage: scripts/build-app.zsh [--dev] [--version V] [--team-id ID] [--identity NAME] [--out DIR]'; exit 2 }
die() { print -ru2 -- "build-app: $*"; exit 1 }
dev=0 version= team= identity=- out=
while (( $# )); do
  case $1 in
    (--dev) dev=1; shift ;;
    (--version) (( $# >= 2 )) || usage; version=$2; shift 2 ;;
    (--team-id) (( $# >= 2 )) || usage; team=$2; shift 2 ;;
    (--identity) (( $# >= 2 )) || usage; identity=$2; shift 2 ;;
    (--out) (( $# >= 2 )) || usage; out=$2; shift 2 ;;
    (*) usage ;;
  esac
done

root=${0:A:h:h}
bundle_id=io.github.ebrindley.agentguard
dist=${out:-$root/dist}
[[ -z $team || $team == [A-Z0-9](#c10) ]] || die "--team-id must be ten capital letters or digits"
if [[ -z $version ]]; then
  if (( dev )); then version=0.0.0; else version=$(/bin/zsh "$root/scripts/next-version"); fi
fi
[[ $version == <->(.<->)# ]] || die "version must be numbers separated by dots: $version"
(( dev )) || [[ -n $team ]] || print -ru2 -- "build-app: warning: no --team-id, so this app will not update itself"

icon="$root/profiles/opencode/assets/AgentGuard.icns"
ents="$root/profiles/opencode/assets/AgentGuard.entitlements"
for f in "$icon" "$ents" "$root/app/Package.swift"; do [[ -f $f ]] || die "missing: ${f#$root/}"; done
# The bundle ID is also the installer's; the two must not drift.
/usr/bin/grep -q "bundle_id=$bundle_id\$" "$root/installer/lib.zsh" || die "installer/lib.zsh uses a different bundle ID"
detect="$root/engine/detect.zsh"
if [[ ! -f $detect ]]; then
  (( dev )) || die "missing: engine/detect.zsh"
  print -ru2 -- "build-app: warning: engine/detect.zsh is missing; the app's Setup cannot find folders"
fi

stage=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/agent-guard-app.XXXXXX")
trap '/bin/rm -rf "$stage"' EXIT

# The engine payload: install.sh and the archive come from one release.sh run
# and are never changed afterwards (the bootstrap embeds the archive's hash).
payload="$stage/payload"
release_args=()
(( dev )) && release_args=(--dev)
/bin/zsh "$root/scripts/release.sh" $release_args --out "$payload" "$version" >/dev/null || die "release.sh failed"
archive="agent-guard-$version.tar.gz"
for f in install.sh "$archive" "$archive.sha256"; do [[ -f $payload/$f ]] || die "release.sh did not write $f"; done

# The binary. Universal when the toolchain can build it, else for this Mac.
swift=/usr/bin/swift
pkg="$root/app"
archs=(--arch arm64 --arch x86_64)
if ! "$swift" build -c release --package-path "$pkg" $archs >&2; then
  print -ru2 -- "build-app: universal build failed; building for this Mac only"
  archs=()
  "$swift" build -c release --package-path "$pkg" >&2 || die "swift build failed"
fi
bin=$("$swift" build -c release --package-path "$pkg" $archs --show-bin-path)
[[ -x $bin/AgentGuard ]] || die "swift build did not produce $bin/AgentGuard"

# The bundle is assembled, signed and verified in the scratch folder; --out
# receives it only once it passes, so a failed build never replaces a good app.
app="$stage/Agent Guard.app"
contents="$app/Contents"
plist="$contents/Info.plist"
/bin/mkdir -p "$contents/MacOS" "$contents/Resources/engine"
/bin/cp -X "$bin/AgentGuard" "$contents/MacOS/AgentGuard"
/bin/cp -X "$icon" "$contents/Resources/AgentGuard.icns"
for f in install.sh "$archive" "$archive.sha256"; do /bin/cp -X "$payload/$f" "$contents/Resources/engine/$f"; done
[[ ! -f $detect ]] || /bin/cp -X "$detect" "$contents/Resources/engine/detect.zsh"

# Info.plist. The usage strings are the applet's (installer/lib.zsh): macOS shows
# them in the privacy prompts OpenCode's processes raise, because this app is
# their responsible process. The three folder keys are only here: adding them to
# the applet would change its ad hoc signature, and macOS would ask again. Their
# text names Setup too, whose search for projects can follow a link into them.
source "$root/installer/lib.zsh"
ag_app_usage_text
usage_text=$REPLY
ag_app_usage_keys
usage_keys=($reply)
folder_text="OpenCode asked for this while running inside Agent Guard, or Agent Guard's Setup is looking for your projects."

pl=/usr/bin/plutil
$pl -create xml1 "$plist"
ins() { $pl -insert "$1" "$2" "$3" "$plist" }
ins CFBundleDevelopmentRegion -string en
ins CFBundleExecutable -string AgentGuard
ins CFBundleIdentifier -string "$bundle_id"
ins CFBundleInfoDictionaryVersion -string 6.0
ins CFBundleName -string "Agent Guard"
ins CFBundleDisplayName -string "Agent Guard"
ins CFBundlePackageType -string APPL
ins CFBundleShortVersionString -string "$version"
ins CFBundleVersion -string "$version"
ins CFBundleIconFile -string AgentGuard
ins LSMinimumSystemVersion -string 15.0
ins LSApplicationCategoryType -string public.app-category.developer-tools
ins NSHighResolutionCapable -bool true
ins NSPrincipalClass -string NSApplication
ins AGNativeApp -bool true
ins AGTeamIdentifier -string "$team"
for k in $usage_keys; do ins "$k" -string "$usage_text"; done
for k in Desktop Documents Downloads; do ins "NS${k}FolderUsageDescription" -string "$folder_text"; done
# A folder dropped on the Dock icon opens OpenCode on it, as the applet did.
$pl -insert CFBundleDocumentTypes -json '[{"CFBundleTypeName":"Folder","CFBundleTypeRole":"Viewer","LSHandlerRank":"None","LSItemContentTypes":["public.folder"]}]' "$plist"

# Compiled icon assets, when the icon tooling exists. Exit 3: actool is not available.
if [[ -f $root/scripts/compile-icon.zsh ]]; then
  partial="$stage/icon.plist"
  rc=0
  /bin/zsh "$root/scripts/compile-icon.zsh" "$contents/Resources" "$partial" || rc=$?
  case $rc in
    (0) /usr/libexec/PlistBuddy -c "Merge $partial" "$plist" ;;
    (3) print -ru2 -- "build-app: actool is not available; keeping the .icns icon" ;;
    (*) die "scripts/compile-icon.zsh failed ($rc)" ;;
  esac
fi
$pl -lint "$plist" >/dev/null || die "Info.plist is not valid"

# Hardened runtime and the entitlements the applet had, so OpenCode's privacy
# requests are not refused before macOS asks.
sign=(--force --sign "$identity" --options runtime --entitlements "$ents")
if [[ $identity == - ]]; then sign+=(--timestamp=none); else sign+=(--timestamp); fi
/usr/bin/codesign $sign "$app" || die "cannot sign the app"
/usr/bin/codesign --verify --strict "$app" || die "the built app fails codesign --verify --strict"

final="$dist/Agent Guard.app"
incoming="$dist/.Agent Guard.app.incoming"
/bin/mkdir -p "$dist"
/bin/rm -rf -- "$incoming"
/usr/bin/ditto "$app" "$incoming" || { /bin/rm -rf -- "$incoming"; die "cannot copy the app into $dist"; }
/usr/bin/codesign --verify --strict "$incoming" || { /bin/rm -rf -- "$incoming"; die "the copied app fails codesign --verify --strict"; }
# The old app is renamed aside, the verified one moved in, and the old one is
# deleted only after that succeeds. A backup left by an interrupted run is never
# deleted before then: if it left no app at --out, it is put back first.
previous="$dist/.Agent Guard.app.previous"
if [[ -e $previous || -L $previous ]]; then
  if [[ ! -e $final && ! -L $final ]]; then
    /bin/mv "$previous" "$final" || { /bin/rm -rf -- "$incoming"; die "cannot restore the app an interrupted build left at $previous"; }
  else
    previous="$previous.$$"
  fi
fi
if [[ -e $final || -L $final ]]; then
  /bin/mv "$final" "$previous" || { /bin/rm -rf -- "$incoming"; die "cannot move the old app aside"; }
fi
if ! /bin/mv "$incoming" "$final"; then
  /bin/rm -rf -- "$incoming"
  [[ ! -e $previous ]] || /bin/mv "$previous" "$final" || die "cannot move the app into place, and the old app is at $previous"
  die "cannot move the app into place"
fi
# Published. The old app and any backup from an interrupted run can go.
for old in "$dist"/.Agent\ Guard.app.previous*(N); do /bin/rm -rf -- "$old"; done

print -r -- "$final"
