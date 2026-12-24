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
  if [ -x "$image" ]; then
    "$image" $grants -- --check-cache "$directory" --check-image "$image" "$@"
    code=$?
    # 125: it was made for something else, or is due for replacement.
    if [ $code != 125 ]; then exit $code; fi
  else
    # An older compiler's image of this program is of no use any more.
    rm -f "$directory"/*-"${sum%% *}".image
  fi
  exec "$tsc" $grants -- --check-cache "$directory" --check-image "$image" "$@"
fi
exec "$tsc" $grants -- "$@"
