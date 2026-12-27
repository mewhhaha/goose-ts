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
  # The name of the image says what it was made for. Programs that would work that out take longer than some checks.
  name() {
    set -f
    IFS=/
    set -- $1
    IFS=%
    key="$*"
    unset IFS
    set +f
  }
  name "$PWD $*"
  if [ ${#key} -gt 150 ]; then key=$(printf '%s\n' "$PWD" "$@" | cksum); key=${key%% *}; fi
  image=$directory/@BUILD@-$key.image
  case $image in /*) ;; *) image=$PWD/$image ;; esac
  for left in "$directory"/.goose-tmp-*; do
    # Something ended the process that wrote it.
    if [ -e "$left" ]; then find "$directory" -maxdepth 1 -name '.goose-tmp-*' -mmin +10 -exec rm -f {} + 2>/dev/null; break; fi
  done
  if [ -x "$image.warm" ] && [ -s "$image.warm" ]; then
    # This one also has a checker, but cannot tell the result of every change. It adds 100 to the exit code of a result.
    # 123 needs an ordered full check. 124 can use the parsed image. Anything else is a fault, and it is not used again.
    "$image.warm" $grants -- --check-cache "$directory" --check-image "$image" "$@" 2> /dev/null
    code=$?
    case $code in
      100 | 101 | 102)
        state=
        { read -r state < "$image.state"; } 2> /dev/null
        if [ "$state" = due ]; then
          # Runs became slower, because each does the work for all changes since it was made. The other image makes a new one.
          echo started > "$image.state"
          {
            "$image" $grants -- --check-cache "$directory" --check-image "$image" "$@"
            # If this result was known, there is no new one, and later runs can still ask for it.
            { read -r state < "$image.state"; } && if [ "$state" = started ]; then printf ready > "$image.state"; fi
          } < /dev/null > /dev/null 2>&1 &
        fi
        exit $((code - 100))
        ;;
      123) exec "$tsc" $grants -- "$@" ;;
      124) ;;
      *) rm -f "$image.warm" ;;
    esac
  fi
  if [ -x "$image" ] && [ -s "$image" ]; then
    "$image" $grants -- --check-cache "$directory" --check-image "$image" "$@"
    code=$?
    # 125: it was made for something else, or is due for replacement. More: it is damaged, or something ended it.
    if [ $code -lt 125 ]; then exit $code; fi
    rm -f "$image" "$image".*
  else
    # An older compiler's image of this program is of no use any more.
    rm -f "$directory"/*-"$key".image "$directory"/*-"$key".image.*
  fi
  exec "$tsc" $grants -- --check-cache "$directory" --check-image "$image" "$@"
fi
exec "$tsc" $grants -- "$@"
