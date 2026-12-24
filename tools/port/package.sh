#!/bin/sh
# Pack a build for a release. Usage: package.sh BUILD_DIR VERSION OUTPUT_DIR
#
# VERSION is TypeScript's version and a counter that goes up with each release, such as 7.1-1.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
build=$(cd "$1" && pwd)
version=$2
mkdir -p "$3"
out=$(cd "$3" && pwd)
case $version in 7.1-[1-9]*) ;; *) echo "package.sh: the version must look like 7.1-1" >&2; exit 1 ;; esac
name=ts-goose-$version-linux-x64
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/$name"
cp "$build/ts-goose" "$build/tsc" "$build/LICENSE-TYPESCRIPT" "$here/../../LICENSE" "$scratch/$name/"
if [ -f "$build/NOTICE-TYPESCRIPT" ]; then cp "$build/NOTICE-TYPESCRIPT" "$scratch/$name/"; fi
# The packed copy has to work from another place.
printf 'export const a: string = 1;\n' > "$scratch/a.ts"
if "$scratch/$name/ts-goose" --noEmit "$scratch/a.ts" > "$scratch/log" || ! grep -q 'error TS2322' "$scratch/log"; then
  cat "$scratch/log" >&2
  echo "package.sh: the build does not report an error in a test file" >&2
  exit 1
fi
tar -C "$scratch" --owner=0 --group=0 --sort=name -czf "$out/$name.tar.gz" "$name"
(cd "$out" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")
echo "$out/$name.tar.gz"
