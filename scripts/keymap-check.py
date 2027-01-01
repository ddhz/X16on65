#!/usr/bin/env python3
"""Can every character of the X16 be typed without ALT? MEGA65 key -> keyboard.vhd -> SMC key code -> the ROM's default layout, dead keys included.

Usage: python3 scripts/keymap-check.py [--list]        (less than 1 s; --list prints every character with the keys that give it)

Read from the sources: the key table in CORE/vhdl/keyboard.vhd, the key codes in upstream's smc_x16.sv, the layout ABC/X16 in the ROM file
($X16_ROM, by default rom.bin in the repository's root). The look-up is that of the ROM's ps2kbd.s; CAPS LOCK is not modelled.
The keys of the menu line "ALT: extra X16 keys" are checked too. How keys become events in time is tb_keyboard's business.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHIFT, ALT, CTRL = 1, 2, 4
ALTGR = ALT | CTRL


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


def unlzsa2(data):
    """Raw LZSA2 block, ends at its end mark"""
    out, pos, half, last = bytearray(), 0, None, 0

    def byte():
        nonlocal pos
        pos += 1
        return data[pos - 1]

    def nibble():
        nonlocal half
        if half is None:
            b = byte()
            half = b & 15
            return b >> 4
        n, half = half, None
        return n

    def length(short, limit, base, word):
        """The length after a field of the token that is at its limit: nibble, byte, word; None = end"""
        if short < limit:
            return short
        n = nibble()
        if n < 15:
            return limit + n
        b = byte()
        if b == word:
            return byte() | byte() << 8
        return None if b == 232 and word == 233 else base + b

    while True:
        token = byte()
        for _ in range(length(token >> 3 & 3, 3, 18, 239)):
            out.append(byte())
        mode, z = token >> 6, (token >> 5 & 1) ^ 1
        if mode == 0:
            last = (nibble() << 1 | z) - 32
        elif mode == 1:
            last = (byte() | z << 8) - 512
        elif mode == 2:
            last = (nibble() << 9 | z << 8) - 8192 - 512
            last += byte()
        elif z:                                                 # 110; 111 = the last offset again
            last = (byte() << 8) - 65536
            last += byte()
        n = length(token & 7, 7, 22, 233)
        if n is None:
            return bytes(out)
        # the word form holds the whole length, the others the length - 2
        for _ in range(n if n > 255 + 22 else n + 2):
            out.append(out[last])


# ---------------- the ROM's layout ----------------
with open(os.environ.get("X16_ROM", os.path.join(ROOT, "rom.bin")), "rb") as f:
    rom = f.read()
name = b"ABC/X16\0"
entry = next(b * 0x4000 for b in range(16) if rom[b * 0x4000:].startswith(name))
start = entry + int.from_bytes(rom[entry + 14:entry + 16], "little") - 0xC000
layout = unlzsa2(rom[start:entry + 0x4000])
tables = {layout[i * 128]: layout[i * 128:i * 128 + 128] for i in range(11)}
dead, p = {}, 11 * 128 + 16
while layout[p] != 0xFF:
    dead[layout[p], layout[p + 1]] = {layout[q]: layout[q + 1] for q in range(p + 3, p + layout[p + 2], 2)}
    p += layout[p + 2]

smc = read("CORE/x16_mister/rtl/smc_x16.sv")
IBM = {int(c, 16) + (0x100 if e else 0): int(n) for c, e, n in re.findall(r"8'h(\w\w): ps2(ext)?_to_ibm = 8'd(\d+);", smc)}


def rom_key(iso, flags, code):
    """(character, None), (None, dead key) or (None, None), as is_reg_key in ps2kbd.s"""
    key = IBM[code]
    table = (0x80 if iso else 0) | flags
    if table not in tables and table & 0x7F in (2, 3, 6, 7) and iso:
        table |= 0x46
    if table not in tables:
        return None, None
    char = tables[table][key]
    return (char, None) if char else (None, (table, key) if (table, key) in dead else None)


# ---------------- keyboard.vhd ----------------
vhd = read("CORE/vhdl/keyboard.vhd")
MEANING = r'(?:(?:real_mods|real_ext|no_mods|with_shift|with_altgr|with_alt)\s*\(x"\w\w"\)|C_NOTHING|meaning_t\'\(.*?\))'


def meaning(text):
    """(code, modifiers), modifiers None = the real ones; None = no key"""
    if text == "C_NOTHING":
        return None
    if text.startswith("meaning_t"):
        bits = re.findall(r"[01]+", text)                       # valid, code, forced, shift, alt, altgr
        assert bits[0] == "1" and bits[2] == "1"
        return int(bits[1], 2), SHIFT * int(bits[3]) | ALT * int(bits[4]) | ALTGR * int(bits[5])
    kind, code = re.match(r'(\w+)\s*\(x"(\w\w)"', text).groups()
    code = int(code, 16)
    return {"real_mods": (code, None), "real_ext": (code | 0x100, None), "no_mods": (code, 0), "with_shift": (code, SHIFT),
            "with_alt": (code, ALT), "with_altgr": (code, ALTGR)}[kind]


body = vhd[vhd.index("case k is\n         -- letters"):vhd.index("when others  => return C_NOTHING;")]
keys = {}                                                       # name: [alone, with Shift, with MEGA]
for k, row in re.findall(r"when m65_(\w+)\s*=>\s*(.*?;(?:\s*else.*?end if;)?)", body, re.S):
    found = [meaning(m) for m in re.findall(MEANING, row, re.S)]
    if "pick(" in row:
        assert len(found) == 3, row
    elif "if shift" in row:
        assert len(found) == 2, row
        found = [found[1], found[0], found[1]]
    else:
        assert len(found) == 1, row
        found *= 3
    keys[k] = found
assert len(keys) == body.count("when m65_"), "a row of the key table was not understood"
block = vhd[vhd.index("if v = V_SHIFT_MEGA or v = V_SHIFT_ALT then"):]
block = block[:block.index("         end if;")]
special = {}
for k, v, m in re.findall(r"if k = m65_(\w+)\s*(?:and v = V_SHIFT_(\w+)\s*)?then return (" + MEANING + ")", block):
    for variant in [v] if v else ["MEGA", "ALT"]:
        special.setdefault((k, variant), meaning(m))
assert special and {k for k, _ in special} <= keys.keys()


def press(key, mods):
    """What the X16 gets: (code, modifiers) or None. mods: "", "Shift", "MEGA", "ALT", "CTRL", "MEGA+Shift", "ALT+Shift" """
    real = sum({"Shift": SHIFT, "MEGA": ALT, "ALT": ALTGR, "CTRL": CTRL}[m] for m in mods.split("+") if m)
    alone, shift, mega = keys[key]
    if mods in ("", "Shift", "MEGA"):
        m = {"": alone, "Shift": shift, "MEGA": mega}[mods]
        if m is None:
            return None
        return m[0], real if m[1] is None else m[1]
    m = special.get((key, mods[:-6])) if mods.endswith("+Shift") else None
    if m:
        return m[0], real if m[1] is None else m[1]
    return None if alone is None else (alone[0], real)


errors = 0


def check(ok, text):
    global errors
    if not ok:
        errors += 1
        print("keymap-check: ERROR:", text)


def show(iso, c):
    return f"${c:02X}" + (f" {bytes([c]).decode('iso8859-15')}" if iso and 0x20 < c and not 0x7F <= c <= 0xA0 else "")


reach = {}
for iso in (0, 1):
    direct, starts = {}, {}
    for key in keys:
        for mods in ("", "Shift", "MEGA", "CTRL", "MEGA+Shift"):
            sent = press(key, mods)
            if sent:
                char, d = rom_key(iso, sent[1], sent[0])
                label = (mods + "+" if mods else "") + key
                if char:
                    direct.setdefault(char, []).append(label)
                elif d:
                    starts.setdefault(d, []).append(label)
    got = {c: list(v) for c, v in direct.items()}
    for d, labels in starts.items():
        for second, char in dead[d].items():
            if second in direct:
                got.setdefault(char, []).extend(f"{x}, then {direct[second][0]}" for x in labels)
    goal = {c for t, chars in tables.items() if t != 0xFF and (t >= 0x80) == bool(iso) for c in chars[1:] if c}
    if iso:
        goal |= {c for group in dead.values() for c in group.values()} | set(range(0x20, 0x7F)) | set(range(0xA0, 0x100))
        for d in dead:
            check(d in starts, f"dead key {d} needs ALT")
    else:
        goal |= set(range(0x20, 0x60)) | set(range(0xA0, 0xE0))
    for c in sorted(goal - got.keys()):
        check(False, f"{'ISO' if iso else 'PETSCII'} {show(iso, c)} cannot be typed without ALT")
    print(f"{'ISO' if iso else 'PETSCII'}: {len(goal)} codes, {len(starts)} dead keys, without ALT")
    if "--list" in sys.argv:
        for c in sorted(got):
            print(f"  {show(iso, c):6} {' | '.join(got[c])}")
    reach[iso] = got

# ---------------- single combinations: keys, mode, result ----------------
GRAVE, TIMES = (0xC6, 1), (0xC7, 40)
for key, mods, iso, want in [
        ("arrow_left", "MEGA", 1, GRAVE), ("arrow_left", "MEGA", 0, 0xDB), ("arrow_left", "ALT", 1, GRAVE), ("arrow_left", "", 1, 0x60),
        ("7", "MEGA", 1, 0xB6), ("7", "ALT", 1, 0xB6), ("7", "MEGA+Shift", 1, 0xE6), ("7", "ALT+Shift", 1, 0xE6),
        ("colon", "MEGA+Shift", 1, 0xC6), ("colon", "ALT+Shift", 1, 0xC6),
        ("semicolon", "MEGA+Shift", 1, TIMES), ("semicolon", "ALT+Shift", 1, TIMES),
        ("semicolon", "ALT", 1, None), ("colon", "ALT", 1, None), ("plus", "Shift", 0, 0xDB), ("plus", "Shift", 1, GRAVE),
        ("f13", "", 0, 0x04), ("f13", "Shift", 0, 0x84), ("f13", "MEGA", 0, 0x06), ("f13", "CTRL", 0, None), ("f13", "ALT", 0, None),
        ("clr_home", "", 0, 0x13), ("clr_home", "Shift", 0, 0x93), ("clr_home", "MEGA", 0, 0x04)]:
    code, flags = press(key, mods)
    char, d = rom_key(iso, flags, code)
    check((char or d) == want, f"{mods} {key}, {'ISO' if iso else 'PETSCII'}: {char or d}, expected {want}")
check(dead[GRAVE][0x65] == 0xE8 and dead[GRAVE][0x20] == 0x60 and dead[TIMES][0x3D] == 0xD7 and dead[0xC6, 19][0x73] == 0xF7, "a dead key's table")

# ---------------- the menu line "ALT: extra X16 keys": the SMC must know every code; what the ROM makes of them ----------------
block = vhd[vhd.index("function layer_key"):]
block = block[:block.index("end function;")]
layer = {k: meaning(m) for k, m in re.findall(r"when m65_(\w+)\s*=>\s*return (" + MEANING + ")", block)}
check(len(layer) == block.count("when m65_") == 19, "a row of layer_key was not understood")
EXTRA = dict(zip("0123456789", b"0123456789"), dot=0x2E, plus=0x2B, minus=0x2D, asterisk=0x2A, slash=0x2F, ins_del=0x94, f13=None, no_scrl=None)
EXTRA["return"] = 0x0D
check(layer.keys() == EXTRA.keys(), "the keys of layer_key")
for k, (code, mods) in layer.items():
    check(mods is None and IBM.get(code), f"ALT + {k}: the SMC does not know ${code:03X}")
    for iso in (0, 1):
        for flags in (0, SHIFT):
            check(rom_key(iso, flags, code)[0] == EXTRA[k], f"ALT + {k}: not the expected character")
check(IBM[0x114] == 64 and IBM[0x11F] == 59, "right Ctrl, left Windows")

print("keymap-check:", f"{errors} errors" if errors else "OK")
sys.exit(errors != 0)
