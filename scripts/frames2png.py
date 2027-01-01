#!/usr/bin/env python3
"""Convert the frame dumps of sim/tb/tb_boot.sv into PNG images (Python standard library only).

Usage: python3 scripts/frames2png.py [folder]
  folder       default: sim/build/boot-verilator

Input: frame_<nnn>.txt, one text line per video line, 6 hex digits (RRGGBB) per pixel.
Output: frame_<nnn>.png next to it. Empty dumps are skipped; shorter lines are padded with black.

Done by DavidH in 2026 and licensed under the GNU GPL v3 or later.
"""
import pathlib
import struct
import sys
import zlib


def png_chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def write_png(path: pathlib.Path, rows: list[bytes], width: int) -> None:
    raw = b"".join(b"\x00" + r for r in rows)          # filter type 0 per row
    ihdr = struct.pack(">IIBBBBB", width, len(rows), 8, 2, 0, 0, 0)  # 8-bit RGB
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr)
                     + png_chunk(b"IDAT", zlib.compress(raw, 6)) + png_chunk(b"IEND", b""))


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    folder = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "sim" / "build" / "boot-verilator"
    files = sorted(folder.glob("frame_*.txt"))
    if not files:
        print(f"frames2png: no frame_*.txt in {folder}", file=sys.stderr)
        return 1
    for txt in files:
        lines = [ln.strip() for ln in txt.read_text().splitlines() if ln.strip()]
        if not lines:
            print(f"skip  {txt.name} (empty)")
            continue
        width = max(len(ln) for ln in lines) // 6
        rows = []
        for ln in lines:
            rows.append(bytes.fromhex(ln).ljust(width * 3, b"\x00"))
        out = txt.with_suffix(".png")
        write_png(out, rows, width)
        print(f"wrote {out.name}: {width} x {len(lines)} pixels")
    return 0


if __name__ == "__main__":
    sys.exit(main())
