#!/usr/bin/env bash
# Check an SD card image: `fsck.fat -n` on its partition, then compare its files with a folder.
# Usage: scripts/check-sd-image.sh <image> [folder]     every file of the folder must be in the image, identical
# The image is only read. Prints the file list; exit status 1 on any difference. scripts/sim.sh runs it too.
set -euo pipefail
img="$1"; folder="${2:-}"
PATH="$PATH:/usr/sbin:/sbin"
start=2048                                       # first sector of the partition, as in scripts/mk-sd-image.sh
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
tail -c +$(( start * 512 + 1 )) "$img" | cp --sparse=always /dev/stdin "$work/part"   # fsck.fat has no offset option
fsck.fat -n "$work/part" > "$work/log" || { cat "$work/log"; echo "check-sd-image.sh: fsck.fat rejects $img" >&2; exit 1; }
# fsck.fat can end with 0 and still report something: a clean file system gives its version and one line of totals
[ "$(wc -l < "$work/log")" -eq 2 ] || { cat "$work/log"; echo "check-sd-image.sh: fsck.fat complains about $img" >&2; exit 1; }
if [ -n "$folder" ]; then
   bad=0
   while IFS= read -r -d '' f; do
      { mcopy -n -i "$work/part" "::/$f" "$work/file" && cmp "$folder/$f" "$work/file"; } || bad=1
      rm -f "$work/file"
   done < <(cd "$folder" && find . -type f -printf '%P\0')
   [ "$bad" -eq 0 ] || { echo "check-sd-image.sh: files differ in $img" >&2; exit 1; }
fi
echo "$(basename "$img"): $(tail -1 "$work/log" | sed 's/^[^:]*: //')${folder:+; files identical}"
