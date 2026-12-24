#!/bin/sh
# ts-goose [--check-cache DIR] ARGUMENTS: tsc with access to files, processes and the terminal's color settings.
self=$0
if [ -h "$self" ]; then self=$(readlink -f "$self"); fi
tsc=${self%/*}/tsc
# An executable with a program in its memory has hundreds of megabytes.
grants="--allow-files / --allow-fork --allow-env FORCE_COLOR --allow-env NO_COLOR --allow-env TERM --output-limit 64000000000"
if [ "${1-}" = --check-cache ] && [ $# -ge 2 ]; then
  directory=$2
  shift 2
  sum=$(printf '%s\n' "$PWD" "$@" | cksum)
  image=$directory/@BUILD@-${sum%% *}.image
  case $image in /*) ;; *) image=$PWD/$image ;; esac
  for left in "$directory"/.goose-tmp-*; do
    # Something ended the process that wrote it.
    if [ -e "$left" ]; then find "$directory" -maxdepth 1 -name '.goose-tmp-*' -mmin +10 -exec rm -f {} +; break; fi
  done
  if [ -x "$image" ] && [ -s "$image" ]; then
    "$image" $grants -- --check-cache "$directory" --check-image "$image" "$@"
    code=$?
    # 125: it was made for something else, or is due for replacement. More: it is damaged, or something ended it.
    if [ $code -lt 125 ]; then exit $code; fi
    rm -f "$image" "$image.latest"
  else
    # An older compiler's image of this program is of no use any more.
    rm -f "$directory"/*-"${sum%% *}".image "$directory"/*-"${sum%% *}".image.latest
  fi
  exec "$tsc" $grants -- --check-cache "$directory" --check-image "$image" "$@"
fi
exec "$tsc" $grants -- "$@"
