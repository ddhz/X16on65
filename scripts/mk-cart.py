#!/usr/bin/env python3
"""Build a test cartridge for the X16: a .crt or a raw image.

Usage: scripts/mk-cart.py [options] <bank 32> <output>
  <bank 32>        16 KB, normally sim/programs/carttest.s assembled (`// sim-cart:` in a testbench)
  <output>         *.crt: with header; *.bin, *.rom: raw, all ROM without a gap
  --bank N[-M]=T   type T for bank N, or banks N to M: 0 none, 1 ROM, 2 RAM, 3 RAM with data, 4 NVRAM, 5 NVRAM with data.
                   Can be repeated. The first one drops the default:
                   .crt: 33 ROM, 34 RAM, 35 RAM with data, 37 NVRAM, 38 NVRAM with data, 255 ROM; raw: 33 and 34 ROM

Banks with data hold: byte = low address byte EOR (bank + 3 x high address byte), addresses $C000 to $FFFF.
The types of all 224 banks are also written at $C100 of bank 32, where carttest.s reads them.
No X16 ROM is needed, and none gets into the file.
"""
import argparse
import sys

SIZE, FIRST, BANKS, TYPES_AT = 16384, 32, 224, 0x100


def pattern(bank):
    return bytes((a & 255) ^ ((bank + 3 * (0xC0 + (a >> 8))) & 255) for a in range(SIZE))


def parse(spec):
    try:
        banks, kind = spec.split('=')
        first, _, last = banks.partition('-')
        first, last, kind = int(first), int(last or first), int(kind)
    except ValueError:
        sys.exit(f'mk-cart: --bank {spec}: expected N=T or N-M=T')
    if not (FIRST < first <= last <= 255 and 0 <= kind <= 5):
        sys.exit(f'mk-cart: --bank {spec}: banks 33 to 255, types 0 to 5')
    return first, last, kind


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('program')
    p.add_argument('output')
    p.add_argument('--bank', action='append', metavar='N[-M]=T')
    args = p.parse_args()
    raw = args.output.endswith(('.bin', '.rom'))
    if not raw and not args.output.endswith('.crt'):
        sys.exit('mk-cart: the output must end with .crt, .bin or .rom')

    types = bytearray(BANKS)
    types[0] = 1
    for spec in args.bank or (['33-34=1'] if raw else ['33=1', '34=2', '35=3', '37=4', '38=5', '255=1']):
        first, last, kind = parse(spec)
        types[first - FIRST:last - FIRST + 1] = bytes([kind]) * (last - first + 1)
    if raw and types.rstrip(b'\0').strip(b'\1'):
        sys.exit('mk-cart: a raw image has only ROM banks, without a gap')

    with open(args.program, 'rb') as f:
        program = bytearray(f.read())
    if len(program) != SIZE or program[:4] != b'CX16':
        sys.exit(f'mk-cart: {args.program}: not 16 KB that begin with CX16')
    program[TYPES_AT:TYPES_AT + BANKS] = types

    out = bytearray()
    if not raw:
        out += b'CX16 CARTRIDGE\r\n' + b'01.00'.ljust(16)
        for text, size in ((b'CARTRIDGE TEST', 32), (b'X16 FOR MEGA65', 32), (b'GPL V3', 32), (b'1', 32)):
            out += text.ljust(size)
        out += bytes(256 - len(out)) + types
    for i, kind in enumerate(types):
        if kind & 1:
            out += program if i == 0 else pattern(FIRST + i)
    with open(args.output, 'wb') as f:
        f.write(out)


if __name__ == '__main__':
    main()
