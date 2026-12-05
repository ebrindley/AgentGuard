#!/bin/zsh -f
# A stand-in for the installed agent-guard CLI (and for detect.zsh). It prints
# responses/<key>.json, where <key> is the arguments without --json joined by
# "_" with "/" written as "%", and exits with the number in responses/<key>.exit.
# The key is "default" when no argument is left. Every call is appended to calls.log.
dir=${0:A:h}
args=(${@:#--json})
key=${(j:_:)args}
key=${key//\//%}
[[ -n $key ]] || key=default
print -r -- "${(j: :)args}" >> "$dir/calls.log"
if [[ $key == sleep ]]; then
  sleep 30
  exit 0
fi
if [[ ! -f $dir/responses/$key.json ]]; then
  print -ru2 -- "no response for $key"
  exit 2
fi
cat "$dir/responses/$key.json"
code=0
[[ -f $dir/responses/$key.exit ]] && code=$(<"$dir/responses/$key.exit")
exit $code
