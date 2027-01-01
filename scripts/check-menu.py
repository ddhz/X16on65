#!/usr/bin/env python3
"""Check M2M's menu: CORE/vhdl/config.vhd against itself and against the C_MENU_* constants.

Usage: python3 scripts/check-menu.py        (no tools needed; scripts/build.sh and make-config.sh run it)
       python3 scripts/check-menu.py --cfg  also prints CFG_FILE and OPTM_SIZE, for make-config.sh
For board R5: X16_BOARD=r5 python3 scripts/check-menu.py. The menu is the same, but its headline and the help pages say more.

M2M checks nothing of this: a menu line is a bit number, so a forgotten line makes an item switch something else.
Checked: lines in OPTM_ITEMS = OPTM_SIZE = entries in OPTM_GROUPS; the line numbers in the comments; separators,
submenus and group numbers; the menu's size in the firmware's memory (MENU_HEAP_SIZE, else M2M stops with "Heap corruption"); load lines (OPTM_G_LOAD_ROM) against C_CRTROMS_MAN_NUM in globals.vhd; the window's size; the text named in the comment of each C_MENU_* constant;
the settings RAM's device and file name in globals.vhd and m2m-rom.asm; the lines and groups only the firmware reads (X16_MENU_* and X16_*_GROUP there);
"<None>" for an empty cartridge slot in config.vhd and m2m-rom.asm; the help pages: table, characters, and that they fit the screen.
Not checked: that CFG_FILE has a new name after a change of the menu.
"""
import re
import sys

sys.dont_write_bytecode = True
import config_vhd
from config_vhd import root

errors = []


def check(ok, what):
    if not ok:
        errors.append(what)


def find(pattern, text, what):
    m = re.search(pattern, text, re.S | re.M)
    if not m:
        sys.exit(f"check-menu: {what} not found")
    return m


config, code = config_vhd.source, config_vhd.code


def number(name):
    return int(find(rf"^constant {name}\s*: natural := (\d+);", code, name)[1])


size, dx, dy = number("OPTM_SIZE"), number("OPTM_DX"), number("OPTM_DY")
cfg_file = config_vhd.string("CFG_FILE")

# Items: one string per source line, each with its number in the comment
block = find(r"^constant OPTM_ITEMS\s*: string :=(.*?);[^\n]*\n", config, "OPTM_ITEMS")[0]
rows = [r for r in block.splitlines() if '"' in r]
items = []
for row in rows:
    m = re.fullmatch(r'\s*(.*")\s*[&;]\s*--\s*(\d+)\b.*', row)
    line = config_vhd.expression(m[1]) if m else ""
    if not line.endswith(r"\n") or line.count("\\") != 1:
        errors.append(f"OPTM_ITEMS: not one line of text with its number: {row.strip()}")
        continue
    line = line[:-2]
    check(int(m[2]) == len(items), f'OPTM_ITEMS: "{line}" is line {len(items)}, its comment says {m[2]}')
    check(line == "" or line.startswith(" "), f'OPTM_ITEMS: "{line}" must start with a space')
    check(len(line) <= dx, f'OPTM_ITEMS: "{line}" is longer than OPTM_DX = {dx}')
    items.append(line)

block = find(r"^constant OPTM_GROUPS\s*: OPTM_GTYPE := \((.*?)\);", code, "OPTM_GROUPS")[1]
groups = [set(re.split(r"\s*\+\s*", g.strip())) for g in block.split(",")]

check(len(items) == size, f"OPTM_ITEMS has {len(items)} lines, OPTM_SIZE is {size}")
check(len(groups) == size, f"OPTM_GROUPS has {len(groups)} entries, OPTM_SIZE is {size}")

KINDS = {"OPTM_G_TEXT", "OPTM_G_CLOSE", "OPTM_G_STDSEL", "OPTM_G_LINE", "OPTM_G_START", "OPTM_G_HEADLINE",
         "OPTM_G_SINGLESEL", "OPTM_G_MOUNT_DRV", "OPTM_G_HELP", "OPTM_G_SUBMENU", "OPTM_G_LOAD_ROM"}
own = {}                                    # our group name -> its lines
main_height, sub_height, height, inside = 0, 0, 0, False
for i, (text, group) in enumerate(zip(items, groups)):
    check((text == "") == ("OPTM_G_LINE" in group), f'line {i} "{text}": empty lines and OPTM_G_LINE must coincide')
    for name in group - KINDS:
        own.setdefault(name, []).append(i)
    # A submenu's first line belongs to the main menu, its last one to the submenu
    if "OPTM_G_SUBMENU" in group and not inside:
        main_height, inside, height = main_height + 1, True, 0
    elif inside:
        height += 1
        if "OPTM_G_SUBMENU" in group:
            inside, sub_height = False, max(sub_height, height)
    else:
        main_height += 1
check(not inside, "a submenu is not closed")
check(sum("OPTM_G_START" in g for g in groups) == 1, "OPTM_G_START must be used once")
check(dy == max(main_height, sub_height), f"OPTM_DY is {dy}, the tallest window has {max(main_height, sub_height)} lines")

numbers = {}
for name, lines in own.items():
    m = re.search(rf"^constant {name}\s*: integer := (\d+);", code, re.M)
    if not m:
        errors.append(f"group {name} is not defined")
        continue
    check(m[1] not in numbers, f"{name} and {numbers.get(m[1])} have the same number")
    numbers[m[1]] = name
    single = [bool(groups[i] & {"OPTM_G_SINGLESEL", "OPTM_G_LOAD_ROM", "OPTM_G_HELP"}) for i in lines]
    check(not any(single) or len(lines) == 1, f"{name}: a single-select group has one line")
    if not any(single):
        check(sum("OPTM_G_STDSEL" in groups[i] for i in lines) == 1, f"{name}: one line must be OPTM_G_STDSEL")

# Load lines: the first one in the menu loads entry 0 of C_CRTROMS_MAN, and so on. The firmware sets their bits, not the user,
# and does not save them, so the core needs no C_MENU_* for them
load = [i for i, g in enumerate(groups) if "OPTM_G_LOAD_ROM" in g]
for i in load:
    text = items[i] if i < len(items) else ""
    check("OPTM_G_STDSEL" not in groups[i], f'line {i} "{text}": a load line cannot be on by default')
    check(text.count("%s") == 1, f'line {i} "{text}": a load line needs one %s, for the file\'s name')
roms = re.sub(r"--.*", "", (root / "CORE/vhdl/globals.vhd").read_text(encoding="utf-8"))
number_man = int(find(r"^constant C_CRTROMS_MAN_NUM\s*: natural := (\d+);", roms, "C_CRTROMS_MAN_NUM")[1])
entries = find(r"^constant C_CRTROMS_MAN\s*: crtrom_buf_array := \((.*?)\);", roms, "C_CRTROMS_MAN")[1].split(",")
check(len(load) == number_man, f"{len(load)} load lines, C_CRTROMS_MAN_NUM is {number_man}")
check(number_man == 0 or len(entries) == 2 * number_man + 1,
      f"C_CRTROMS_MAN has {len(entries)} values, {number_man} entries need {2 * number_man + 1}")

# The settings RAM's device and file name are in globals.vhd (loading) and in our firmware (saving)
firmware = (root / "CORE/m2m-rom/m2m-rom.asm").read_text(encoding="utf-8")
for what, vhdl, asm in (("device", r'^constant C_DEV_X16_NVRAM\s*:.*?x"(\w+)"', r"^X16_NV_DEV\s+\.EQU 0x(\w+)"),
                        ("name", r'^constant X16_NVRAM_NAME\s*:.*?"([^"]*)"', r'^X16_NV_NAME\s+\.ASCII_W "([^"]*)"')):
    a, b = find(vhdl, roms, f"settings RAM's {what}")[1], find(asm, firmware, f"settings RAM's {what}")[1]
    check(a == b, f"settings RAM's {what}: {a} in globals.vhd, {b} in m2m-rom.asm")

# Memory, one word per character ("\n" is two): options.asm, HELP_MENU. Record, text and its end, three words per line, one;
# then a line of the window for each submenu, load line and one more. No virtual drives
heap = int(find(r"^MENU_HEAP_SIZE\s+\.EQU (\d+)", firmware, "MENU_HEAP_SIZE")[1])
submenus = sum("OPTM_G_SUBMENU" in g and "OPTM_G_CLOSE" not in g for g in groups)
need = 19 + sum(len(i) + 2 for i in items) + 1 + 3 * size + 1 + (dx + 2) * (submenus + len(load) + 1)
check(need <= heap, f"the menu needs {need} words, MENU_HEAP_SIZE is {heap}")

# Empty cartridge slot: the menu and the file browser say the same
a = find(r'^constant OPTM_S_CRTROM\s*: string := "([^"]*)"', config, "OPTM_S_CRTROM")[1]
b = find(r'^X16_NONE_NAME\s+\.ASCII_W "([^"]*)"', firmware, "X16_NONE_NAME")[1]
check(a == b, f"empty slot: {a} in config.vhd, {b} in m2m-rom.asm")
check(int(find(r"^X16_NONE_DATA\s+\.EQU (\d+)", firmware, "X16_NONE_DATA")[1]) == len(b) + 2, "X16_NONE_DATA is not the name's length + 2")

# Help pages: WHS(1) belongs to the first help line of the menu, and so on. The firmware breaks no line and does not stop at the frame
try:
    pages = config_vhd.help_pages()
except ValueError as e:
    errors.append(str(e))
    pages = []
help_lines = [i for i, g in enumerate(groups) if "OPTM_G_HELP" in g]
check(not pages or len(pages) == 1 + len(help_lines), f"{len(help_lines)} help lines, WHS has {len(pages)} elements, the first one for the welcome page")
for name in (n for p in pages for n in p):
    page = config_vhd.string(name)
    check(len(page) < 4095, f"{name}: longer than 4094 characters")
    check(page.endswith(r"\n"), f"{name} must end with \\n")
    text = page.split(r"\n")[:-1]
    check(len(text) <= 28, f"{name} has {len(text)} lines, the screen has room for 28")
    for t in text:
        check(len(t) <= 38, f'{name}: "{t}" has {len(t)} characters, the screen has room for 38')
        check(all(" " <= c <= "~" and c != "\\" for c in t), f'{name}: "{t}": only ASCII, no backslash')

# Lines read by the firmware, not by the core: `X16_MENU_x .EQU <line> ; "<text of that line>"`. They need no C_MENU_*, but the whole
# group must be there. Their group: `X16_x_GROUP .EQU <number> ; OPTM_G_x`
asm_lines, asm_groups = {}, set()
for m in re.finditer(r'^X16_MENU_(\w+)([^\n]*)$', firmware, re.M):
    c = re.fullmatch(r'\s+\.EQU (\d+)\s*;\s*"([^"]*)"\s*', m[2])
    if not c:
        errors.append(f"m2m-rom.asm: X16_MENU_{m[1]} needs a number and its line's text as comment")
        continue
    line = int(c[1])
    text = items[line].strip() if line < len(items) else None
    check(line not in asm_lines, f"m2m-rom.asm: X16_MENU_{m[1]} and X16_MENU_{asm_lines.get(line)} have the same line")
    check(text == c[2], f'm2m-rom.asm: X16_MENU_{m[1]} = {line} should be "{c[2]}", the menu has "{text}"')
    asm_lines[line] = m[1]
for m in re.finditer(r"^(X16_\w+_GROUP)\s+\.EQU (\d+)\s*;\s*(\w+)", firmware, re.M):
    asm_groups.add(m[3])
    check(numbers.get(m[2]) == m[3], f"m2m-rom.asm: {m[1]} = {m[2]} is {numbers.get(m[2])}, not {m[3]}")
for name, lines in own.items():
    found = [i for i in lines if i in asm_lines]
    check(not found or found == lines, f"m2m-rom.asm: only lines {found} of {name}, which has {lines}")
    check(not found or name in asm_groups, f"m2m-rom.asm: no X16_*_GROUP for {name}")

# Constants: `constant C_MENU_x : natural := <line>; -- "<text of that line>"`
for path in ("CORE/vhdl/mega65.vhd", "sim/tb/tb_main.vhd"):
    source = (root / path).read_text(encoding="utf-8")
    seen = {}
    for m in re.finditer(r"^\s*constant (C_MENU_\w+)\s*:([^\n]*)$", source, re.M):
        c = re.fullmatch(r'\s*natural\s*:=\s*(\d+);\s*--\s*"([^"]*)"\s*', m[2])
        if not c:
            errors.append(f"{path}: {m[1]} needs a number and its line's text as comment")
            continue
        line = int(c[1])
        check(line not in seen, f"{path}: {m[1]} and {seen.get(line)} have the same line")
        seen[line] = m[1]
        text = items[line].strip() if line < len(items) else None
        check(text == c[2], f'{path}: {m[1]} = {line} should be "{c[2]}", the menu has "{text}"')
    for name, lines in own.items():
        for i in lines:
            check(i in seen or i in load or i in help_lines or i in asm_lines, f'{path}: no C_MENU_* for line {i} "{items[i].strip()}"')

if errors:
    print("\n".join(f"check-menu: {e}" for e in errors), file=sys.stderr)
    sys.exit(1)
if "--cfg" in sys.argv[1:]:
    print(cfg_file, size)
else:
    print(f"check-menu: {size} lines, OK; settings file {cfg_file}; board {config_vhd.board.upper()}, headline '{config_vhd.string('X16_NAME')}'")
