#!/usr/bin/env python3
"""Run the firmware's routine that saves the X16's settings RAM (MAIN_LOOP_TASK in CORE/m2m-rom/m2m-rom.asm) in QNICE's emulator.

Usage: source scripts/env.sh; scripts/nvram-save-test.py          (5 s; first make_rom.sh, docs/building.md)

The program is the real m2m-rom.out with M2M's FAT32 library, and M2M's own ROSM_SAVE for the menu's settings. Models: the settings RAM's
QNICE device (as nvram.vhd), the few framework registers these routines use, and card images with FAT32 (mkfs.fat, mtools).
After each run the whole image is compared: no byte outside the files that were to be written may change.
Everything goes into sim/build/nvram-save/. The emulator is compiled there from a copy of M2M/QNICE/emulator.
"""
import ctypes
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True
import qnice_emu
from qnice_emu import constant, root

work = root / "sim/build/nvram-save"
os.environ["PATH"] += ":/usr/sbin:/sbin"

DRIVER = r"""
/* the framework's registers and devices in front of the emulator's memory */
unsigned int t_dev, t_win, t_cfm_addr, t_cfm[16], t_nv[89], t_changed, t_bad;
char t_cfg_name[64];
int t_change_at = -1;                 /* the X16 writes byte 5 after this many reads of the settings RAM */
unsigned int access_memory(unsigned int a, unsigned int op, unsigned int v) {
  a &= 0xffff; v &= 0xffff;
  unsigned int *reg = a == 0xfff4 ? &t_dev : a == 0xfff5 ? &t_win : a == T_CFM_ADDR ? &t_cfm_addr : a == T_CFM_DATA ? &t_cfm[t_cfm_addr & 15] : 0;
  if (reg) { if (op == WRITE_MEMORY) *reg = v; return *reg; }
  if (a >= 0xff10 && a < 0xff18) return 2;            /* serial port: always ready to send, the text is dropped */
  if (a < 0x7000 || a > 0x7fff) return qnice_memory(a, op, v);
  a -= 0x7000;
  if (t_dev == 0x0102 && t_win == 0 && a < 89) {
    if (op == WRITE_MEMORY) { t_bad++; return v; }
    v = t_nv[a];
    if (t_change_at >= 0 && t_change_at-- == 0) { t_nv[5] ^= 0xff; t_changed = 1; }
    return v;
  }
  if (t_dev == 0x0102 && t_win == 0xffff) { if (op == WRITE_MEMORY) t_changed = 0; return t_changed; }
  if (t_dev == 0x0002 && op == READ_MEMORY) return t_win == T_CFG_FILE && a < sizeof t_cfg_name ? t_cfg_name[a] : 0;
  t_bad++;
  return 0xeeee;
}
"""


def card(name, files):
    """FAT32 image, one sector per cluster. Files in this order, so their places differ between cards."""
    path = work / name
    path.unlink(missing_ok=True)
    quiet = dict(check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["truncate", "-s", "64M", path], **quiet)
    subprocess.run(["sfdisk", "-q", path], input=b"label: dos\nstart=2048, type=c\n", **quiet)
    subprocess.run(["mkfs.fat", "-F", "32", "-s", "1", "--offset", "2048", path, str((131072 - 2048) // 2)], **quiet)
    fat = f"{path}@@1M"
    subprocess.run(["mmd", "-i", fat, "::x16"], **quiet)
    for file, data in files:
        (work / "file").write_bytes(data)
        # the firmware says /X16: a card with the folder in lower case must work as well
        subprocess.run(["mcopy", "-i", fat, work / "file", f"::x16/{file}"], **quiet)
    return path


def read(path, file):
    return subprocess.run(["mtype", "-i", f"{path}@@1M", f"::x16/{file}"], check=True, stdout=subprocess.PIPE).stdout


q, sym = qnice_emu.build(work, DRIVER, {"T_CFM_ADDR": "M2M$CFM_ADDR", "T_CFM_DATA": "M2M$CFM_DATA", "T_CFG_FILE": "M2M$CFG_CFG_FILE"})
CODE = 0xFE80                                   # HALT, the return address of the routines
STACK = 0xFE00
FILE_LEN = 89
MENU = int(re.search(r"^constant OPTM_SIZE\s*: natural := (\d+);", (root / "CORE/vhdl/config.vhd").read_text(encoding="utf-8"), re.M)[1])
DEVICE, SELECTED = constant("M2M$RAMROM_DEV"), (0x1234, 0x0567)


def var(name):
    return ctypes.c_uint.in_dll(q, name)


def peek(a):
    return q.access_memory(a, 0, 0)


def poke(a, v):
    q.access_memory(a, 1, v)


BUFFER_OWNER = 0x11                             # FAT32$DEV_BUFFERED_FDH
errors = 0


def check(ok, what):
    global errors
    if not ok:
        errors += 1
        print(f"ERROR: {case}: {what}")


def run(label):
    """Call a routine as RSUB does. All registers and the device selection must come back."""
    poke(CODE, 0xE000)
    poke(STACK - 1, CODE)
    q.write_register(13, STACK - 1)
    q.write_register(14, 1)
    for r in range(13):
        q.write_register(r, 0x1111 * r)
    var("t_dev").value, var("t_win").value = SELECTED
    check(q.t_run(sym[label]) == 0, f"{label} does not end")
    regs = [q.read_register(r) for r in range(14)]
    check(regs == [0x1111 * r for r in range(13)] + [STACK], f"{label} changes registers: {regs}")
    check(var("t_bad").value == 0, "access to another device or a write into the settings RAM")


def set_nv(data):
    (ctypes.c_uint * 89).in_dll(q, "t_nv")[:] = list(data)
    var("t_changed").value = 1


def save(path, writes, expected):
    """One round of the main loop. `writes`: sectors written; expected: {file: content} of files that may change"""
    before = bytearray(path.read_bytes())
    poke(sym["HANDLE_DEV"] + BUFFER_OWNER, 0x9999)
    count, changed = var("t_writes").value, var("t_changed").value
    run("MAIN_LOOP_TASK")
    for handle in ("CONFIG_DEVH", "HANDLE_DEV"):
        check(not changed or peek(sym[handle] + BUFFER_OWNER) == 0, f"{handle} still trusts the sector buffer")
    check((var("t_dev").value, var("t_win").value) == SELECTED, "device selection not restored")
    check(var("t_writes").value - count == writes, f"{var('t_writes').value - count} sectors written, expected {writes}")
    compare(path, before, expected)


def compare(path, before, expected):
    for file, data in expected.items():
        old = read_before(before, file)
        sector = old.ljust(512, b"\0")
        places = [i for i in range(0, len(before), 512) if before[i:i + 512] == sector]
        check(len(places) == 1, f"test: {file} is not unique in the image")
        place = places[0]
        before[place:place + len(data)] = data
    check(path.read_bytes() == before, "the card is not as expected")


def read_before(image, file):
    (work / "before.img").write_bytes(image)
    return read(work / "before.img", file)


def attach(path):
    q.sd_attach(str(path).encode())


def pattern(seed):
    return bytes((seed * 29 + i * 7) & 0xFF for i in range(FILE_LEN))


def menu_save(path, expected):
    """M2M saves the menu's settings after a change of line 3. expected: the file must be written, or nothing at all"""
    for i in range(16):
        poke(sym["OLD_SETTINGS"] + i, 0)
    (ctypes.c_uint * 16).in_dll(q, "t_cfm")[:] = [1 << 3] + [0] * 15
    before = bytearray(path.read_bytes())
    run("ROSM_SAVE")
    compare(path, before, {"x16cfg": bytes(int(i == 3) for i in range(MENU))} if expected else {})


def config_file():
    return peek(sym["CONFIG_FILE"])


(ctypes.c_char * 64).in_dll(q, "t_cfg_name").value = b"/x16/x16cfg"
poke(sym["OPTM_ICOUNT"], MENU)
poke(sym["CONFIG_FILE"], sym["CONFIG_DEVH"])     # as after a start with a settings file
cfg = bytes([0xFF] * MENU)
empty = bytes(88) + b"\xff"
filler = bytes(range(256)) * 9

case = "nothing changed"
a = card("a.img", [("rom.bin", filler), ("x16nvram", empty), ("x16cfg", cfg)])
attach(a)
var("t_changed").value = 0
save(a, 0, {})

case = "normal save"
set_nv(pattern(1))
save(a, 1, {"x16nvram": pattern(1)})
check(var("t_changed").value == 0, "'changed' is still set")
check(config_file() == sym["CONFIG_DEVH"], "M2M's settings file is not open any more")
menu_save(a, True)

case = "same content"
set_nv(pattern(1))
save(a, 0, {})
check(var("t_changed").value == 0, "'changed' is still set")

for at in (0, 5, 60, 88):
    case = f"the X16 writes while byte {at} is copied"
    set_nv(pattern(10 + at))
    ctypes.c_int.in_dll(q, "t_change_at").value = at
    run("MAIN_LOOP_TASK")
    check(var("t_changed").value == 1, "the second change is lost")
    run("MAIN_LOOP_TASK")
    final = bytearray(pattern(10 + at))
    final[5] ^= 0xFF
    check(read(a, "x16nvram") == final, "wrong content after the second save")

case = "another card, other places"
b = card("b.img", [("x16cfg", bytes([0xFE] * MENU)), ("first", filler), ("x16nvram", bytes(87) + b"\x01\xff"), ("last", filler[:700])])
attach(b)
set_nv(pattern(2))
save(b, 1, {"x16nvram": pattern(2)})
menu_save(b, True)

for size in (0, 88, 90, 512, 65536 + 89):
    case = f"file with {size} bytes"
    c = card("c.img", [("x16nvram", bytes([0x5A] * size)), ("x16cfg", cfg)])
    attach(c)
    set_nv(pattern(3))
    save(c, 0, {})
    check(var("t_changed").value == 0, "it would try again without a change")
    save(c, 0, {})
    menu_save(c, True)

case = "no file"
d = card("d.img", [("other", filler), ("x16cfg", cfg)])
attach(d)
set_nv(pattern(4))
save(d, 0, {})
menu_save(d, True)

case = "card with a foreign settings file for the menu"
e = card("e.img", [("x16nvram", empty), ("x16cfg", bytes([0xFF] * (MENU + 1)))])
attach(e)
set_nv(pattern(5))
save(e, 1, {"x16nvram": pattern(5)})
check(config_file() == 0, "M2M would still write its settings file")
menu_save(e, False)

case = "no card, then a card again"
poke(sym["CONFIG_FILE"], sym["CONFIG_DEVH"])
q.sd_detach()
set_nv(pattern(6))
before = a.read_bytes()
run("MAIN_LOOP_TASK")
check(config_file() == 0, "M2M would still write its settings file")
attach(a)
menu_save(a, False)
check(a.read_bytes() == before, "written without a change")
set_nv(pattern(7))
save(a, 1, {"x16nvram": pattern(7)})

if errors:
    sys.exit(f"nvram-save-test: {errors} errors")
print("nvram-save-test: passed")
