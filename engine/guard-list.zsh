# The Guard List's rules, shared by engine/launch and agent-guard list: the section
# headings, how an entry is read, and the roots a section refuses. The caller has set
# home. Changing a rule here changes what the launcher enforces.

within() { [[ $2 == / || $1 == "$2" || $1 == "$2"/* ]] }

# Applies . and .. and drops repeated slashes without consulting the disk. REPLY.
lexical() {
  local component resolved=/
  local -a parts
  parts=("${(@s:/:)1}")
  for component in $parts; do
    case $component in
      (''|.) ;;
      (..) resolved=${resolved:h} ;;
      (*) resolved="${resolved%/}/$component" ;;
    esac
  done
  REPLY=$resolved
}

# A list line that opens a section sets REPLY to its name.
list_section() {
  case ${(U)1} in
    (ALLOW(|[[:space:]]#[-:#]*)) REPLY=allow ;;
    (READ([[:space:]]##|-)ONLY(|[[:space:]]#[-:#]*)) REPLY=readonly ;;
    (DENY(|[[:space:]]#[-:#]*)) REPLY=deny ;;
    (*) return 1 ;;
  esac
}

# An entry's meaning must not depend on filesystem state a session can write:
# a quoted entry is taken literally, an unquoted one has its Finder escapes
# removed, and neither choice consults the disk. Every symlink the resolution
# passes through is reported in link_nodes so the caller can pin it. A second
# argument takes the path as it is, for one that is not a list line.
normalize() {
  local p=$1 component target resolved=/ quoted=0 hops=0
  local -a parts
  if [[ -z ${2:-} ]]; then
    if [[ $p == (\"*\"|\'*\') ]]; then p=${p[2,-2]}; quoted=1; fi
    if (( ! quoted )) && [[ $p == *\\* ]]; then p=${(Q)p}; fi
    [[ $p == '~' || $p == '~/'* ]] && p=$home${p#\~}
  fi
  [[ $p == /* ]] || return 1
  # Follow one link at a time, so every link on the way is recorded, and apply
  # .. to what is already resolved. Resolving a whole chain in one step would
  # leave the links inside it unrecorded and so replaceable.
  # Missing suffixes remain usable for DENY and READ ONLY entries.
  parts=("${(@s:/:)p}")
  while (( $#parts )); do
    component=$parts[1]
    shift parts
    case $component in
      (''|.) continue ;;
      (..) resolved=${resolved:h}; continue ;;
    esac
    target="${resolved%/}/$component"
    if [[ -L $target ]]; then link_nodes+=("$target"); fi
    # A dangling link keeps its own name, as the rules for a missing target say,
    # so it is recorded but not followed.
    if [[ -L $target && -e $target ]] && (( hops < 32 )); then
      (( ++hops ))
      component=$(/usr/bin/readlink -- "$target") || return 1
      # A relative target resolves against the link's own folder, which
      # resolved already names; an absolute one restarts from the root.
      [[ $component == /* ]] && resolved=/
      parts=("${(@s:/:)component}" "${(@)parts}")
      continue
    fi
    resolved=$target
  done
  REPLY=$resolved
}

typeset -aU link_nodes
essential=(/ $home $home/Library $home/.config $home/.local $home/.cache
           /usr /bin /sbin /System /Library /private /dev /opt /Applications)
sensitive=($home/Library/Application\ Support $home/.config $home/.local)
