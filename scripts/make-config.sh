#!/usr/bin/env bash
# Write an empty settings file for M2M's menu: OPTM_SIZE bytes $FF = "use the defaults, save from now on".
# Also an empty file for the X16's own settings (CORE/vhdl/nvram.vhd): 88 bytes $00 and $FF, a wrong checksum = "the ROM's defaults".
# Usage: scripts/make-config.sh [folder]     (default: CORE/CORE-<board>.runs/impl_1, git-ignored, next to the .cor)
# The board: environment variable X16_BOARD, r6 (default) or r5. The files are the same for both.
# The name and the size come from CORE/vhdl/config.vhd. M2M never creates this file: without it nothing is saved.
# Where to copy it: README.md, "The folder X16".
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
board="${X16_BOARD:-r6}"
folder="${1:-$root/CORE/CORE-${board^^}.runs/impl_1}"
cfg="$(python3 "$root/scripts/check-menu.py" --cfg)"
read -r name size <<< "$cfg"
mkdir -p "$folder"
out="$folder/$(basename "$name")"
bash "$root/M2M/tools/make_config.sh" "$out" "$size"
[ "$(wc -c < "$out")" -eq "$size" ] || { echo "make-config.sh: $out does not have $size bytes" >&2; exit 1; }
echo "$out: $size bytes; copy it to the tray SD card as $name"
nvram="$(sed -nE 's/^constant X16_NVRAM_NAME .*"(.*)".*/\1/p' "$root/CORE/vhdl/globals.vhd")"
out="$folder/$(basename "$nvram")"
{ head -c 88 /dev/zero; printf '\377'; } > "$out"
[ "$(wc -c < "$out")" -eq 89 ] || { echo "make-config.sh: $out does not have 89 bytes" >&2; exit 1; }
echo "$out: 89 bytes; copy it to the tray SD card as $nvram"
