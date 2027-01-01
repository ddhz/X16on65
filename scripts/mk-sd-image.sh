#!/usr/bin/env bash
# Build the SD card images for the simulator, and the same test files in a folder for a real card.
#
# Usage: scripts/mk-sd-image.sh            all of the below, in sim/build/ (git-ignored)
#        scripts/mk-sd-image.sh <folder>   only the test files, into <folder> (new or empty)
#
#   sd-files/   the test files. For a real card: copy its contents to the root of a freshly formatted FAT32 card
#   sd.img      the card: 64 MiB (131072 sectors), MBR, one partition from sector 2048, type $0C, FAT32, label X16TEST,
#               1 sector per cluster (FAT32 needs at least 65525 clusters)
#   sd2.img     "another card", same layout, label X16OTHER, with OTHER.PRG only
#
# Test files, all made here:
#   HELLO.PRG                              BASIC, prints HELLO FROM SD and 42
#   BIG.BIN                                70000 bytes, no load address. Byte i = (i % 256) * (1 + 2 * (i / 65536)) + 37 * (i / 256),
#                                          modulo 256, integer divisions: no two sectors are the same
#   SUB/INSIDE.PRG                         BASIC, prints INSIDE SUB
#   A long file name for the X16.txt       text
#   CHECK.PRG                              BASIC: loads BIG.BIN as many times as asked and compares the ROM's CRC of every RAM bank
#   RAMTEST.PRG                            memory test of all RAM banks: sim/programs/ramtest.s
#   FRAG.BIN                               5000 bytes, BIG.BIN's formula + 1; in sd.img no two of its clusters are neighbours
#
# The images are for the simulator only. Two runs give the same images. No root needed. Before: source scripts/env.sh (ca65).
#
# Licensed under the GNU GPL v3 or later.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/sim/build"
total=131072         # sectors of 512 bytes
start=2048           # first sector of the partition
size=$(( total - start ))

die() { echo "mk-sd-image.sh: $*" >&2; exit 1; }
PATH="$PATH:/usr/sbin:/sbin"   # sfdisk and the FAT tools live there on openSUSE
for t in ca65 ld65 python3 truncate sfdisk mkfs.fat fsck.fat mmd mcopy mdel; do command -v "$t" >/dev/null || die "$t not found"; done

export SOURCE_DATE_EPOCH=1798286400 TZ=UTC     # 2026-12-26 12:00: fixed dates (mtools reads this variable)

make_files() {   # <folder> <other card's folder, or nothing>
   local tmp; tmp="$(mktemp -d)"
   mkdir -p "$1"
   ca65 "$root/sim/programs/ramtest.s" -o "$tmp/ramtest.o"
   ld65 -t none "$tmp/ramtest.o" -o "$1/RAMTEST.PRG"
   touch -d "@$SOURCE_DATE_EPOCH" "$1/RAMTEST.PRG"
   rm -r "$tmp"
   python3 - "$@" <<'PY'
import os, re, sys

def basic(*lines):
    """Tokenised BASIC program with its load address, $0801."""
    out, addr = bytearray([0x01, 0x08]), 0x0801
    for number, body in lines:
        addr += 4 + len(body) + 1
        out += addr.to_bytes(2, 'little') + number.to_bytes(2, 'little') + body + b'\0'
    return bytes(out + b'\0\0')

TOKENS = {'END': b'\x80', 'FOR': b'\x81', 'NEXT': b'\x82', 'DATA': b'\x83', 'INPUT': b'\x85', 'READ': b'\x87', 'IF': b'\x8b',
          'RESTORE': b'\x8c', 'GOSUB': b'\x8d', 'RETURN': b'\x8e', 'POKE': b'\x97', 'PRINT': b'\x99', 'SYS': b'\x9e', 'TO': b'\xa4',
          'THEN': b'\xa7', '+': b'\xaa', '-': b'\xab', '*': b'\xac', '>': b'\xb1', '=': b'\xb2', '<': b'\xb3', 'PEEK': b'\xc2',
          'BLOAD': b'\xce\x95', 'BANK': b'\xce\x98'}      # x16-rom/basic/tokens.s
def tokens(line):
    """'10 PRINT 1' -> (10, body). Only the keywords above; text in quotes stays as it is."""
    number, body = line.split(' ', 1)
    words = '|'.join(re.escape(w) for w in sorted(TOKENS, key=len, reverse=True))
    return int(number), b''.join(TOKENS.get(p, p.encode()) for p in re.findall('"[^"]*"|' + words + '|.', body))

def crc(data):          # the KERNAL's memory_crc: polynomial $1021, start value $FFFF
    c = 0xFFFF
    for byte in data:
        c ^= byte << 8
        for _ in range(8): c = (c << 1 ^ (0x1021 if c & 0x8000 else 0)) & 0xFFFF
    return c

PRINT, TIMES = b'\x99', b'\xac'
def big(i): return ((i % 256) * (1 + 2 * (i // 65536)) + 37 * (i // 256)) % 256

big_bin = bytes(big(i) for i in range(70000))
# Banks 1 to 9 are cleared first, so an old copy cannot pass; the rest of bank 9 must stay 0. $FEE4 = memory_fill, $FEEA = memory_crc,
# with r0 = $A000 (address), r1 = 8192 (length) and the CRC in r2; $30C = register A for SYS
check = '''10 INPUT"HOW MANY TIMES";R
20 FORI=1TOR:E=0:RESTORE
30 FORB=1TO9:BANKB:GOSUB100:POKE$30C,0:SYS$FEE4:NEXT
40 T=TI:BLOAD"BIG.BIN",8,1,$A000:T=TI-T
50 FORB=1TO9:BANKB:GOSUB100:SYS$FEEA:READC
60 IFPEEK(6)+256*PEEK(7)<>CTHENPRINT"BANK"B"WRONG":E=1
70 NEXT:F=F+E:PRINTI"TIME"T;:IFE=0THENPRINT"GOOD"
80 IFE=1THENPRINT"BAD"
90 NEXT:PRINT"BAD LOADS:"F:BANK1:END
100 POKE2,0:POKE3,160:POKE4,0:POKE5,32:RETURN
200 DATA''' + ','.join(str(crc(big_bin.ljust(9 * 8192, b'\0')[b * 8192:][:8192])) for b in range(9))

files = {
    'HELLO.PRG': basic((10, PRINT + b'"HELLO FROM SD"'), (20, PRINT + b'6' + TIMES + b'7')),
    'BIG.BIN': big_bin,
    'CHECK.PRG': basic(*map(tokens, check.split('\n'))),
    'SUB/INSIDE.PRG': basic((10, PRINT + b'"INSIDE SUB"')),
    'A long file name for the X16.txt': b'A FILE WITH A LONG NAME.\r',
    'FRAG.BIN': bytes((big(i) + 1) % 256 for i in range(5000)),
}
other = {'OTHER.PRG': basic((10, PRINT + b'"ANOTHER CARD"'))}
for folder, contents in zip(sys.argv[1:], (files, other)):
    for name, data in contents.items():
        path = os.path.join(folder, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'wb') as f: f.write(data)
        os.utime(path, (int(os.environ['SOURCE_DATE_EPOCH']),) * 2)
PY
}

new_image() {    # <image> <label> <volume id>
   rm -f "$1"
   truncate -s $(( total * 512 )) "$1"
   printf 'label: dos\nlabel-id: 0x%s\nstart=%d, size=%d, type=c\n' "$3" "$start" "$size" | sfdisk --quiet "$1"
   # mkfs.fat counts the size in blocks of 1 KiB; -h = hidden sectors, the partition's first sector
   mkfs.fat --invariant -F 32 -s 1 -n "$2" -i "$3" -h "$start" --offset "$start" "$1" $(( size / 2 )) > /dev/null
}

if [ $# -gt 0 ]; then
   [ ! -e "$1" ] || [ -z "$(ls -A "$1")" ] || die "$1 is not empty"
   make_files "$1"
   echo "$1: test files; copy its contents to the root of the card"
   exit
fi

files="$build/sd-files"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
rm -rf "$files"
make_files "$files" "$work/other"

img="$work/sd.img"; fs="$img@@$(( start * 512 ))"
new_image "$img" X16TEST 58313654
# FRAG.BIN goes into the holes left by every second one of 24 files of one cluster
for i in $(seq -w 1 24); do head -c 512 /dev/zero > "$work/FILL$i"; done
mcopy -i "$fs" "$work"/FILL* ::/
for i in $(seq -w 1 2 24); do mdel -i "$fs" "::/FILL$i"; done
# mtools looks for free clusters from the FSInfo sector's hint onwards: "unknown" makes it start at the beginning
python3 - "$img" "$start" <<'PY'
import sys
with open(sys.argv[1], 'r+b') as f:
    f.seek((int(sys.argv[2]) + 1) * 512 + 492); f.write(b'\xff' * 4)
PY
mcopy -m -i "$fs" "$files/FRAG.BIN" ::/
mdel -i "$fs" '::/FILL*'
mcopy -m -i "$fs" "$files/HELLO.PRG" "$files/BIG.BIN" "$files/A long file name for the X16.txt" ::/
mcopy -m -i "$fs" "$files/CHECK.PRG" "$files/RAMTEST.PRG" ::/
mmd -i "$fs" ::/SUB
mcopy -m -i "$fs" "$files/SUB/INSIDE.PRG" ::/SUB/

new_image "$work/sd2.img" X16OTHER 4F544852
mcopy -m -i "$work/sd2.img@@$(( start * 512 ))" "$work/other/OTHER.PRG" ::/

bash "$root/scripts/check-sd-image.sh" "$img" "$files"
bash "$root/scripts/check-sd-image.sh" "$work/sd2.img" "$work/other"
mv "$img" "$work/sd2.img" "$build/"
echo "sim/build: sd.img, sd2.img, sd-files/"
