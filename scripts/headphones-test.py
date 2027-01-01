#!/usr/bin/env python3
"""Run the firmware's routine for the headphone volume (X16_HP_SET in CORE/m2m-rom/m2m-rom.asm) in QNICE's emulator.

Usage: source scripts/env.sh; python3 scripts/headphones-test.py          (2 s; first make_rom.sh, docs/building.md)

The program is the real m2m-rom.out, entered through M2M's two hooks, PREP_START and OSM_SEL_POST. The model of M2M's I2C controller has
only its registers; the words themselves are checked against sim/programs/headphones.txt, which sim/tb/tb_headphones.vhd sends through
the real controller. Menu lines and group: CORE/vhdl/config.vhd.
Everything goes into sim/build/headphones-emu/.
"""
import ctypes
import re
import sys

sys.dont_write_bytecode = True
import qnice_emu
from qnice_emu import constant, root

DRIVER = r"""
unsigned int t_dev, t_win, t_cfm_addr, t_cfm[16], t_bad;
unsigned int t_log[64], t_n;          /* writes into the I2C controller: address, data, ... */
/* status reads until: another transfer ends, ours begins (still "idle" until then), ours ends. -1: never */
int t_before, t_begin, t_length, t_nack, t_sent, t_reads;
int t_code;                           /* result code, written into the settings RAM (device 0x0102) */
int gone(int *n) { if (*n == 0) return 1; if (*n > 0) (*n)--; return 0; }
unsigned int access_memory(unsigned int a, unsigned int op, unsigned int v) {
  a &= 0xffff; v &= 0xffff;
  unsigned int *reg = a == 0xfff4 ? &t_dev : a == 0xfff5 ? &t_win : a == T_CFM_ADDR ? &t_cfm_addr : a == T_CFM_DATA ? &t_cfm[t_cfm_addr & 15] : 0;
  if (reg) { if (op == WRITE_MEMORY) *reg = v; return *reg; }
  if (a < 0x7000 || a > 0x7fff) return qnice_memory(a, op, v);
  if (t_dev == 0x0102 && t_win == 0 && a == 0x7019 && op == WRITE_MEMORY) { t_code = v; return v; }
  if (t_dev != 0x0005 || t_win != 0) { t_bad++; return 0xeeee; }
  if (op == WRITE_MEMORY) {
    if (t_before != 0 || t_sent) t_bad++;                        /* the controller is busy */
    if (t_n < 64) { t_log[t_n++] = a; t_log[t_n++] = v; }
    if (a == 0x70f0) t_sent = 1;
    return v;
  }
  if (a != 0x70f1) { t_bad++; return 0xeeee; }
  t_reads++;
  if (!t_sent) return gone(&t_before) ? 1 : 0;
  if (!gone(&t_begin)) return 1;
  if (!gone(&t_length)) return t_length > 20 ? 2 : 0;            /* busy, then the rest of the transfer */
  v = t_nack ? 5 : 1; t_nack = 0;
  return v;
}
"""

q, sym = qnice_emu.build(root / "sim/build/headphones-emu", DRIVER, {"T_CFM_ADDR": "M2M$CFM_ADDR", "T_CFM_DATA": "M2M$CFM_DATA"})

# The menu, from config.vhd (scripts/check-menu.py has checked it)
config = (root / "CORE/vhdl/config.vhd").read_text(encoding="utf-8")
size = int(re.search(r"^constant OPTM_SIZE\s*: natural := (\d+);", config, re.M)[1])
group = int(re.search(r"^constant OPTM_G_HEADPHONES\s*: integer := (\d+);", config, re.M)[1])
menu = {int(m[2]): int(m[1]) for m in re.finditer(r'^\s*" (-?\d+) dB\\n"\s*&\s*--\s*(\d+)', config, re.M)}
words = {}
for text in (root / "sim/programs/headphones.txt").read_text().splitlines():
    if not text.startswith("--"):
        level, *rest = text.split()
        words[int(level)] = [int(w, 16) for w in rest]
assert sorted(menu.values()) == sorted(words), f"menu {menu}, headphones.txt {list(words)}"

# The cartridge group redraws its menu line, and there is no menu here: M2M's routine returns at once (cartridge-menu-test.py runs it)
q.access_memory(sym["M2M$FORCE_MENU"], 1, 0x0DBC)       # RET
# PREP_START then looks for the settings files, and there is no card here (settings-message-test.py)
q.access_memory(sym["X16_CFG_CHECK"], 1, 0x0DBC)

CODE, STACK, SELECTED = 0xFE80, 0xFE00, (0x1234, 0x0567)
errors = 0


def var(name):
    return ctypes.c_int.in_dll(q, name)


def check(ok, what):
    global errors
    if not ok:
        errors += 1
        print(f"ERROR: {case}: {what}")


def run(label, line, r8=0x8888, before=0, begin=12, length=600, nack=0, others=True):
    """Call a hook as RSUB does, with this menu line on (None: none), all lines outside the submenu too if `others`.
    Returns the writes into the I2C controller."""
    on = [i == line if i in menu else others for i in range(256)]
    (ctypes.c_uint * 16).in_dll(q, "t_cfm")[:] = [sum(on[16 * b + i] << i for i in range(16)) for b in range(16)]
    q.access_memory(sym["OPTM_ICOUNT"], 1, size)
    for name, value in dict(t_before=before, t_begin=begin, t_length=length, t_nack=nack, t_sent=0, t_reads=0, t_code=0, t_n=0, t_bad=0).items():
        var(name).value = value
    q.access_memory(CODE, 1, 0xE000)
    q.access_memory(STACK - 1, 1, CODE)
    q.write_register(13, STACK - 1)
    q.write_register(14, 1)
    for r in range(13):
        q.write_register(r, 0x1111 * r)
    q.write_register(8, r8)
    var("t_dev").value, var("t_win").value = SELECTED
    check(q.t_run(sym[label]) == 0, f"{label} does not end")
    regs = [q.read_register(r) for r in range(14)]
    check(regs[8:10] == [0, 0], f"{label} returns an error, which is fatal: {regs[8:10]}")
    check(regs[:8] + regs[10:] == [0x1111 * r for r in (*range(8), 10, 11, 12)] + [STACK], f"{label} changes registers: {regs}")
    check((var("t_dev").value, var("t_win").value) == SELECTED, "device selection not restored")
    check(var("t_bad").value == 0, "wrong access, or a write while the controller is busy")
    log = (ctypes.c_uint * 64).in_dll(q, "t_log")[:var("t_n").value]
    return list(zip(log[::2], log[1::2]))


def expected(level):
    return list(zip((0x7000, 0x7001, 0x7002, 0x70F0), words[level]))


for line, level in menu.items():
    for others in (True, False):
        case = f"{level} dB, other lines {'on' if others else 'off'}"
        for hook, r8 in (("PREP_START", 0x8888), ("OSM_SEL_POST", group)):
            got = run(hook, line, r8, others=others)
            check(got == expected(level), f"{hook} writes {[(hex(a), hex(v)) for a, v in got]}")
            check((var("t_begin").value, var("t_length").value) == (0, 0), f"{hook} does not wait for the end")
            check(var("t_code").value == 1, "wrong result code")

case = "another menu group"
for other in range(1, 256):
    if other != group:
        check(run("OSM_SEL_POST", 20, other) == [] and var("t_reads").value == 0, f"group {other} uses the I2C controller")

case = "no line selected"
check(run("PREP_START", None) == expected(min(menu.values())), "not the quietest level")

case = "the bus is busy at first"
check(run("PREP_START", 22, before=3000) == expected(menu[22]), "wrong words")

case = "no acknowledge"
check(run("PREP_START", 22, length=100, nack=1) == expected(menu[22]), "wrong words")
check(var("t_code").value == 2, "wrong result code")

case = "the bus is never free"
check(run("PREP_START", 22, before=-1) == [], "it writes all the same")
check(var("t_code").value == 3, "wrong result code")
most = var("t_reads").value

case = "the transfer never begins"
check(run("PREP_START", 22, begin=-1) == expected(menu[22]), "wrong words")
check(var("t_code").value == 4, "wrong result code")

case = "the transfer never ends"
check(run("OSM_SEL_POST", 22, group, length=-1) == expected(menu[22]), "wrong words")
check(var("t_code").value == 5, "wrong result code")

if errors:
    sys.exit(f"headphones-test: {errors} errors")
print(f"headphones-test: passed; it gives up after {most} status reads")
