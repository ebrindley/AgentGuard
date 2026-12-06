#!/bin/zsh -f
# usage: detect.zsh [--home DIR] [--json]
# What a first launch of Agent Guard needs to know about this Mac: project
# folders, credential folders, cloud logins and where OpenCode is. It reads
# nothing but folder listings, file existence and key names (never values), and
# it needs no other Agent Guard file: the app runs it from its bundle before any
# install, as /bin/zsh -f detect.zsh. An installed release carries it as
# agent-guard's `detect`, and agent-guard sources it for the OpenCode lookups.
#
# Sourced, it only defines functions; the caller sets home first.

# Built-in data. Twins in profiles/opencode/harness.zsh (cli_search, app_paths,
# app_bundle_id and credential_paths); a change to one is applied to both, and
# test/status.mjs compares them.
ag_detect_setup() {
  ag_detect_cli_names=(opencode)
  ag_detect_cli_search=(/opt/homebrew/bin/opencode /usr/local/bin/opencode "$home/.opencode/bin/opencode")
  ag_detect_app_paths=(/Applications/OpenCode.app "$home/Applications/OpenCode.app")
  ag_detect_app_bundle_id=ai.opencode.desktop
  ag_detect_agent_guard_apps=("/Applications/Agent Guard.app" "$home/Applications/Agent Guard.app")
  ag_detect_credentials=("$home"/{.ssh,.gnupg,.aws,.git-credentials,.netrc,.npmrc,.secrets,.docker/config.json,.kube/config,.config/git/credentials,.config/gcloud,.azure,.pypirc,.password-store})
  ag_detect_guard_engines=("$home/Library/Application Support/AgentGuard" "$home/Library/Application Support/OpenCodeGuard")
}

# The absolute PATH entries, the fixed install locations, then the desktop app's bundled CLI, as
# next_cli in engine/launch finds it, apart from the recorded binding. A command
# inside a guard engine folder is the guard's own shim, never OpenCode. REPLY is
# the executable; 1 when there is none.
ag_detect_opencode_cli() {
  emulate -L zsh
  setopt extended_glob
  local d f e n
  ag_detect_setup
  for d in $path; do
    [[ $d == /* ]] || continue
    for n in $ag_detect_cli_names; do
      f="$d/$n"
      [[ -x $f && ! -d $f ]] || continue
      for e in $ag_detect_guard_engines; do
        [[ ${f:A} == "${e:A}"/* ]] && continue 2
      done
      REPLY=$f
      return 0
    done
  done
  for f in $ag_detect_cli_search; do
    [[ -x $f && ! -d $f ]] || continue
    for e in $ag_detect_guard_engines; do
      [[ ${f:A} == "${e:A}"/* ]] && continue 2
    done
    REPLY=$f
    return 0
  done
  if ag_detect_opencode_app && [[ -x $REPLY/Contents/Resources/opencode-cli ]]; then
    REPLY=$REPLY/Contents/Resources/opencode-cli
    return 0
  fi
  return 1
}

# The native Agent Guard app: the first of its two install folders that holds it,
# with the AgentGuard executable and AGNativeApp true. A link does not count, and
# neither does the older AppleScript app. REPLY is the app folder; 1 when there is none.
ag_detect_native_app() {
  emulate -L zsh
  local a
  ag_detect_setup
  for a in $ag_detect_agent_guard_apps; do
    [[ -x $a/Contents/MacOS/AgentGuard && ! -L $a ]] || continue
    [[ $(/usr/bin/plutil -extract AGNativeApp raw -o - "$a/Contents/Info.plist" 2>/dev/null) == true ]] && { REPLY=$a; return 0 }
  done
  return 1
}

# The OpenCode desktop app: the known folders, then Spotlight by bundle ID, as
# find_app in engine/launch. REPLY is the app folder; 1 when there is none.
ag_detect_opencode_app() {
  emulate -L zsh
  local a
  ag_detect_setup
  for a in $ag_detect_app_paths ${(f)"$(/usr/bin/mdfind "kMDItemCFBundleIdentifier == '$ag_detect_app_bundle_id'" 2>/dev/null)"}; do
    [[ -d $a/Contents/MacOS ]] && { REPLY=$a; return 0 }
  done
  return 1
}

# CLI: REPLY is the version of the OpenCode executable CLI, read from files and
# never by running it, because the command may sit in a folder a session can
# write. A Homebrew Cellar path names it in the version folder; an npm package
# names it in the package.json above the resolved executable. 1 when neither
# applies, for example for the opencode.ai installer's binary. The app's bundled
# CLI takes the app's version from its Info.plist, which the caller reads.
ag_detect_cli_version() {
  emulate -L zsh
  setopt extended_glob
  local real=${1:A} dir v
  if [[ $real == (#b)*/Cellar/[^/]##/([^/]##)/* ]]; then
    v=${match[1]%%_<->}
    [[ $v == <->.<->.<->* ]] && { REPLY=$v; return 0 }
    return 1
  fi
  dir=${real:h}
  repeat 4; do
    if [[ -f $dir/package.json ]]; then
      v=$(ag_detect_json "$dir/package.json" 'if type == "object" and (.name | type) == "string" and (.name | test("^(@opencode/|opencode)")) and (.version | type) == "string" then .version else empty end') || return 1
      [[ $v == <->.<->.<->* && $v != *[[:space:]]* ]] && { REPLY=$v; return 0 }
      return 1
    fi
    [[ $dir == / ]] && return 1
    dir=${dir:h}
  done
  return 1
}

# FILE FILTER: prints jq's output of FILTER over the JSON document in FILE, which
# may have comments and trailing commas as OpenCode's .jsonc does. 1 unless FILE
# (after links) is a readable file of at most 1 MiB holding exactly one complete
# JSON document; stray text after it is a parse error. Only the first MiB is
# read. FILTER must not fail on any value, so a failure means the file is not JSON.
ag_detect_json() {
  emulate -L zsh
  local text
  [[ -f $1 && -r $1 && $(/usr/bin/stat -L -f %z -- "$1" 2>/dev/null) -le 1048576 ]] || return 1
  text=$(/usr/bin/head -c 1048576 -- "$1" 2>/dev/null) || return 1
  print -r -- "$text" | /usr/bin/jq -rs "if length == 1 then (.[0] | ($2)) else empty end" 2>/dev/null && return 0
  print -r -- "$text" | /usr/bin/awk '
    { buf = buf (NR > 1 ? "\n" : "") $0 }
    END {
      n = length(buf); out = ""; ws = ""; pend = 0; instr = 0
      for (i = 1; i <= n; i++) {
        c = substr(buf, i, 1)
        if (instr) {
          out = out c
          if (c == "\\") { i++; out = out substr(buf, i, 1) } else if (c == "\"") instr = 0
          continue
        }
        d = substr(buf, i + 1, 1)
        if (c == "/" && d == "/") { while (i <= n && substr(buf, i, 1) != "\n") i++; c = "\n" }
        else if (c == "/" && d == "*") {
          i += 2
          while (i < n && !(substr(buf, i, 1) == "*" && substr(buf, i + 1, 1) == "/")) i++
          i++; c = " "
        }
        if (c == " " || c == "\t" || c == "\n" || c == "\r") { if (pend) ws = ws c; else out = out c; continue }
        if (pend) { if (c != "}" && c != "]") out = out ","; out = out ws; pend = 0; ws = "" }
        if (c == ",") { pend = 1; continue }
        out = out c
        if (c == "\"") instr = 1
      }
      if (pend) out = out ","
      printf "%s", out
    }' 2>/dev/null | /usr/bin/jq -rs "if length == 1 then (.[0] | ($2)) else empty end" 2>/dev/null
}

# Folders at depth 1 and 2 below DIR that hold a .git, without following links,
# whatever their names. node_modules and .git are skipped, and a hidden folder at
# depth 1 is counted but not entered. REPLY is the count. The scan stops at a
# fixed number of folders, so a huge tree cannot make it slow.
ag_detect_repos() {
  emulate -L zsh
  setopt extended_glob null_glob
  local top=$1 a b
  integer n=0 budget=20000
  for a in $top/*(/D); do
    [[ ${a:t} == (node_modules|.git) ]] && continue
    (( budget-- > 0 )) || break
    [[ ( -d $a/.git || -f $a/.git ) && ! -L $a/.git ]] && (( n++ ))
    [[ ${a:t} == .* ]] && continue
    for b in $a/*(/D); do
      [[ ${b:t} == (node_modules|.git) ]] && continue
      (( budget-- > 0 )) || break 2
      [[ ( -d $b/.git || -f $b/.git ) && ! -L $b/.git ]] && (( n++ ))
    done
  done
  REPLY=$n
}

# ID PATH: one cloud provider's entry for the cloud list, as JSON in REPLY. ID is
# aws, gcloud or azure. OpenCode uses the provider when its config (opencode.json
# or .jsonc) names it in model, small_model or provider, or when its login store
# holds a login for it. Only provider names leave jq, never a value of the files.
ag_detect_cloud() {
  emulate -L zsh
  local id=$1 dir=$2 present=false used=false reason= f n
  local -a ids names
  local conf="$home/.config/opencode" auth="$home/.local/share/opencode/auth.json"
  case $id in
    (aws) ids=(amazon-bedrock) ;;
    (gcloud) ids=(google-vertex google-vertex-anthropic) ;;
    (azure) ids=(azure) ;;
  esac
  [[ -e $dir || -L $dir ]] && present=true
  for f in $conf/opencode.json $conf/opencode.jsonc; do
    names=(${(f)"$(ag_detect_json "$f" '
      def pid: if type == "string" then split("/")[0] else empty end;
      if type == "object" then
        ((.model | pid), (.small_model | pid), (if (.provider | type) == "object" then .provider | keys[] else empty end))
      else empty end')"})
    for n in $names; do
      (( ${ids[(Ie)$n]} )) && { used=true; reason="OpenCode's config $f names $n."; break 2 }
    done
  done
  if [[ $used == false ]]; then
    names=(${(f)"$(ag_detect_json "$auth" 'if type == "object" then keys[] else empty end')"})
    for n in $names; do
      (( ${ids[(Ie)$n]} )) && { used=true; reason="OpenCode's login store $auth has a $n login."; break }
    done
  fi
  REPLY=$(/usr/bin/jq -cn --arg id "$id" --arg path "$dir" --argjson present $present --argjson used $used --arg reason "$reason" \
    '{id: $id, path: $path, present: $present, usedByOpenCode: $used, reason: (if $reason == "" then null else $reason end)}')
}

# The detect --json object in REPLY.
ag_detect_json_report() {
  emulate -L zsh
  setopt extended_glob
  local c best= cli= app=
  local -a projects credential_args cloud_args
  integer top=-1
  ag_detect_setup
  for c in "$home"/{Developer,Projects,dev,code,src,repos,github}; do
    [[ -d $c ]] || continue
    ag_detect_repos "$c"
    projects+=("$c" "$REPLY")
    (( REPLY > top )) && { top=$REPLY; best=$c }
  done
  for c in $ag_detect_credentials; do
    credential_args+=("$c" $([[ -e $c || -L $c ]] && print true || print false))
  done
  for c in aws:.aws gcloud:.config/gcloud azure:.azure; do
    ag_detect_cloud "${c%%:*}" "$home/${c#*:}"
    cloud_args+=("$REPLY")
  done
  ag_detect_opencode_cli && cli=$REPLY
  ag_detect_opencode_app && app=$REPLY
  REPLY=$(/usr/bin/jq -cn --arg best "$best" --arg cli "$cli" --arg app "$app" \
    --argjson projects "$(/usr/bin/jq -cn '[$ARGS.positional as $p | range(0; $p | length; 2) | {path: $p[.], repos: ($p[. + 1] | tonumber)}]' --args "${projects[@]}")" \
    --argjson credentials "$(/usr/bin/jq -cn '[$ARGS.positional as $p | range(0; $p | length; 2) | {path: $p[.], present: ($p[. + 1] == "true")}]' --args "${credential_args[@]}")" \
    --argjson cloud "$(/usr/bin/jq -cs '.' <<<"${(F)cloud_args}")" \
    '{ok: true, projects: $projects, suggested: (if $best == "" then null else $best end), credentials: $credentials, cloud: $cloud,
      opencode: {cli: (if $cli == "" then null else $cli end), app: (if $app == "" then null else $app end)}}')
}

# The usage errors exit 2 without JSON; every other failure under --json is the
# {"ok":false,...} object on stdout.
ag_detect_main() {
  emulate -L zsh
  setopt no_unset extended_glob
  local arg given= json=0 text
  while (( $# )); do
    case $1 in
      (--json) json=1; shift ;;
      (--home) (( $# >= 2 )) || { print -ru2 'usage: detect.zsh [--home DIR] [--json]'; return 2 }; given=$2; shift 2 ;;
      (*) print -ru2 'usage: detect.zsh [--home DIR] [--json]'; return 2 ;;
    esac
  done
  if [[ ! -x /usr/bin/jq ]]; then
    (( json )) && print -r -- '{"ok":false,"error":"/usr/bin/jq is missing","code":"missing-tool"}' || print -ru2 'detect: /usr/bin/jq is missing'
    return 1
  fi
  home=${given:-${HOME:-}}
  home=${home%/}
  if [[ $home != /* || ! -d $home ]]; then
    text='no usable home folder'
    if (( json )); then /usr/bin/jq -cn --arg e "$text" '{ok: false, error: $e, code: "bad-home"}'; else print -ru2 -- "detect: $text"; fi
    return 1
  fi
  if ! ag_detect_json_report 2>/dev/null || [[ -z $REPLY ]]; then
    text='cannot build the report'
    if (( json )); then /usr/bin/jq -cn --arg e "$text" '{ok: false, error: $e, code: "detect-failed"}'; else print -ru2 -- "detect: $text"; fi
    return 1
  fi
  if (( json )); then
    print -r -- "$REPLY"
  else
    /usr/bin/jq -r '
      "Project folders: " + (if (.projects | length) == 0 then "none found" else (.projects | map("\(.path) (\(.repos) repos)") | join(", ")) end),
      "Suggested folder: " + (.suggested // "none"),
      "Credentials present: " + ((.credentials | map(select(.present) | .path) | join(", ")) | if . == "" then "none" else . end),
      (.cloud[] | "Cloud \(.id): " + (if .present then "present" else "absent" end) + (if .usedByOpenCode then "; " + .reason else "" end)),
      "OpenCode CLI: " + (.opencode.cli // "not found"),
      "OpenCode app: " + (.opencode.app // "not found")' <<<"$REPLY"
  fi
}

[[ $ZSH_EVAL_CONTEXT == *:file* ]] || ag_detect_main "$@"
