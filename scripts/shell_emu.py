"""The whole firmware from START_SHELL on, in QNICE's emulator, for the tests of what the user sees: scripts/cartridge-menu-test.py and
scripts/settings-message-test.py.

The board, for the texts that differ: environment variable X16_BOARD, r6 or r5 (config_vhd.py).

Real: m2m-rom.out, a FAT32 image as the tray card, the menu of CORE/vhdl/config.vhd, the lists of globals.vhd.
Models: M2M's registers, screen memory and keyboard; cart_loader.vhd as the firmware sees it (status, answer, error text; its rules for the
content: only the first bytes). The loader itself: tb cart. Everything goes into sim/build/<folder>/.
"""
import ctypes
import os
import re
import subprocess
import sys

import config_vhd
import qnice_emu
from qnice_emu import constant, root

os.environ["PATH"] += ":/usr/sbin:/sbin"

DRIVER = r"""
unsigned int t_dev, t_win, t_reg[8], t_keys, t_cfm_addr, t_cfm[16], t_bad, t_bad_dev;
unsigned int t_screen[4096], t_config[0x400][1024], t_help[16][16][4096], t_sys[0x40][4096];
unsigned int t_cart_status, t_cart_bytes, t_cart_error, t_cart_empty; /* loader: status, bytes, error, times emptied */
char t_cart_start[16], t_text[256], t_log[65536]; int t_n;
int t_i2c, t_rom, t_rom_writes, t_rom_pc;
void t_cart_write(unsigned int v) {
  if (v == t_cart_status) return;                                     /* as cart_loader.vhd: only a change counts */
  t_cart_status = v;
  if (v == 0) t_cart_empty++;
  if (v == 1) { t_cart_bytes = 0; memset(t_cart_start, 0, 16); }
  if (v == 3) t_cart_error = !memcmp(t_cart_start, "C64 CARTRIDGE", 13) ? 5 : memcmp(t_cart_start, "CX16", 4) ? 6 : 0;
}
/* a start after power-off: the models and the program's RAM are empty; the card stays */
void t_power_on(void) {
  t_dev = t_win = t_keys = t_cfm_addr = t_cart_status = t_cart_bytes = t_cart_error = t_n = t_i2c = 0;
  memset(t_reg, 0, sizeof t_reg); memset(t_cfm, 0, sizeof t_cfm); memset(t_screen, 0, sizeof t_screen); memset(t_log, 0, sizeof t_log);
  t_reg[0] = 1;
  for (unsigned int a = 0x8000; a < 0xfee0; a++) qnice_memory(a, WRITE_MEMORY, 0);
}
unsigned int access_memory(unsigned int a, unsigned int op, unsigned int v) {
  a &= 0xffff; v &= 0xffff;
  int w = op == WRITE_MEMORY;
  if (a >= 0xffe0 && a < 0xffe8) { if (w) t_reg[a - 0xffe0] = v; return t_reg[a - 0xffe0]; }
  if (a == 0xffe8) return ~t_keys & 0xffff;
  if (a == T_CFM_ADDR) { if (w) t_cfm_addr = v & 15; return t_cfm_addr; }
  if (a == T_CFM_DATA) { if (w) t_cfm[t_cfm_addr] = v; return t_cfm[t_cfm_addr]; }
  if (a == 0xfff4) { if (w) t_dev = v; return t_dev; }
  if (a == 0xfff5) { if (w) t_win = v; return t_win; }
  /* cycle counter: the emulator's own gives a wrong high word. This one is faster, so that the wait for the SD card is short */
  static unsigned long long clock; clock += 64;
  if (a == 0xff08 || a == 0xff09 || a == 0xff0a) return clock >> 16 * (a - 0xff08) & 0xffff;
  if (a >= 0xff10 && a < 0xff18) { if (w && a == 0xff13 && t_n < 65535) t_log[t_n++] = v; return 2; }
  if (w && a < 0x7000 && t_rom) { t_rom_writes++; t_rom_pc = read_register(PC); return v; }          /* ROM, as in the MEGA65 */
  if (a < 0x7000 || a > 0x7fff) return qnice_memory(a, op, v);
  a -= 0x7000;
  switch (t_dev) {
    case 0x0000: if (t_win) break; if (w) t_screen[a] = v; return t_screen[a];
    case 0x0001: case 0x0003: case 0x0100: return 0;                  /* colours, filter, the X16's ROM */
    case 0x0002: if (!w && t_win >= 0x1000 && t_win < 0x2000) return (t_win & 255) < 16 ? t_help[t_win >> 8 & 15][t_win & 15][a] : 0xeeee;
                 return !w && t_win < 0x400 && a < 1024 ? t_config[t_win][a] : 0;
    case 0x0005: if (w) { if (a == 0xf0) t_i2c = 2; return v; } return t_i2c && --t_i2c ? 0 : 1;
    case 0x0102: return 0;                                            /* settings RAM: never changed */
    case 0x00ff: if (w || t_win >= 0x40) break; return t_sys[t_win][a];
    case 0x0101:
      if (t_win != 0xffff) {                                          /* bytes of the file */
        if (!w || t_cart_status != 1) break;
        if (t_cart_bytes < 16) t_cart_start[t_cart_bytes] = v;
        t_cart_bytes++; return v;
      }
      if (w) { if (a == 0) t_cart_write(v); return v; }
      if (a == 0) return t_cart_status == 3 && t_cart_error ? 2 : t_cart_status;
      if (a == 0x10) return t_cart_status != 3 ? 0 : t_cart_error ? 3 : 2;
      if (a == 0x11) return t_cart_error;
      if (a >= 0x100 && a < 0x100 + 32) return t_cart_error == 5 ? "For the C64, not X16 "[a - 0x100] : "Not an X16 cartridge "[a - 0x100];
      return 0;
  }
  t_bad++; t_bad_dev = t_dev;
  return 0xeeee;
}
void t_start(unsigned int pc) { write_register(PC, pc); }
int t_steps(long n) { while (n--) if (execute()) return 1; return 0; }
"""

# ---- config.vhd as M2M's device shows it
config, text = config_vhd.code, config_vhd.string
values = {"true": 1, "false": 0}
for name, value in re.findall(r"constant (\w+)\s*:\s*(?:natural|integer|boolean)\s*:=\s*([^;]+);", config):
    value = re.sub(r"16#(\w+)#", r"0x\1", value.strip())
    values[name] = values[value] if value in values else int(value, 0) if re.fullmatch(r"\w+", value) else None


groups = [sum(values[n.strip()] for n in g.split("+")) for g in re.search(r"OPTM_GROUPS\s*: OPTM_GTYPE := \((.*?)\);", config, re.S)[1].split(",")]
cfg_file = text("CFG_FILE")

CP437 = {201: "+", 187: "+", 200: "+", 188: "+", 205: "=", 186: "|", 196: "-", 199: "|", 182: "|", 185: "|", 204: "|", 7: "*", 17: "<", 16: ">", 254: "#"}


class Shell:
    def __init__(self, name, folder):
        """name: the test's, for its messages"""
        self.name, self.case, self.errors = name, "start", 0
        self.work = root / "sim/build" / folder
        self.q, self.sym = qnice_emu.build(self.work, DRIVER, {"T_CFM_ADDR": "M2M$CFM_ADDR", "T_CFM_DATA": "M2M$CFM_DATA"})
        ctypes.c_int.in_dll(self.q, "t_rom").value = 1
        self.q.t_steps.argtypes = [ctypes.c_long]
        self.devices()

    def uint(self, name):
        return ctypes.c_uint.in_dll(self.q, name)

    def check(self, ok, what):
        if not ok:
            self.errors += 1
            print(f"ERROR: {self.case}: {what}\n{self.screen()}")

    def start(self, image):
        """Power on with this card."""
        self.q.sd_attach(str(image).encode())
        self.q.t_power_on()
        self.q.write_register(13, 0xFEE0)
        self.q.write_register(14, 1)
        self.q.t_start(self.sym["START_SHELL"])

    def finish(self):
        if "--show" in sys.argv and self.uint("t_rom_writes").value:
            print(f"{self.uint('t_rom_writes').value} writes to the ROM's addresses, the last one before {self.uint('t_rom_pc').value:04x}")
        if self.uint("t_bad").value:
            self.errors += 1
            print(f"ERROR: {self.uint('t_bad').value} wrong accesses, the last one to device {self.uint('t_bad_dev').value:04x}")
        if self.errors:
            sys.exit(f"{self.name}: {self.errors} errors")
        print(f"{self.name}: passed")

    def devices(self):
        """The contents of config.vhd and globals.vhd as M2M's devices show them"""
        self.table = ((ctypes.c_uint * 1024) * 0x400).in_dll(self.q, "t_config")
        def put(selector, data):
            for i, v in enumerate(data):
                self.table[constant(f"M2M$CFG_{selector}")][i] = ord(v) if isinstance(v, str) else int(v)
        for selector, name in dict(DIR_START="DIR_START", CFG_FILE="CFG_FILE", OPTM_ITEMS="OPTM_ITEMS", OPTM_MSTR="OPTM_S_MOUNT", OPTM_CRSTR="OPTM_S_CRTROM",
                                   OPTM_SSTR="OPTM_S_SAVING").items():
            put(selector, text(name))
        put("OPTM_GROUPS", [(g & 0xD0FF) for g in groups])
        for selector, bit in dict(STDSEL=8, LINES=9, START=10, MOUNT=11, HELP=13, SINGLE=15, CRTROM=16).items():
            put(f"OPTM_{selector}", [g >> bit & 1 for g in groups])
        put("OPTM_ICOUNT", [len(groups)])
        put("OPTM_DIM", [values["OPTM_DX"] + 2, values["OPTM_DY"] + 2])
        general = [0] * 16
        for i, name in re.findall(r"when (\d+)\s*=> return [^;]*?\((\w+)(?:, 16\)\))?\);", config[config.index("function getGenConf"):]):
            general[int(i)] = values[name]
        put("GENERAL", general)
        pages = (((ctypes.c_uint * 4096) * 16) * 16).in_dll(self.q, "t_help")
        for i, names in enumerate(config_vhd.help_pages()):
            for j, name in enumerate(names):
                for k, c in enumerate(text(name)):
                    pages[i][j][k] = ord(c)
            for j in range(16):
                pages[i][j][4095] = len(names)
        # ---- system information, globals.vhd
        info = ((ctypes.c_uint * 4096) * 0x40).in_dll(self.q, "t_sys")
        for window in (0x10, 0x11):
            info[window][0], info[window][1], info[window][2] = 40 << 8 | 30, 0, 40 << 8 | 30
        info[0x20][0], info[0x20][1] = 1, 2
        names = "/X16/rom.bin\0/X16/x16nvram\0"
        for base, data in ((0x100, [0, 0x101, 0xEEEE]), (0x200, [0, 0x100, 3, 0, 0, 0x102, 4, names.index("/X16/x16n"), 0xEEEE]), (0x300, [ord(c) for c in names])):
            info[0x20][base:base + len(data)] = data

    def card(self, name, files):
        path = self.work / name
        quiet = dict(check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["truncate", "-s", "64M", path], **quiet)
        subprocess.run(["sfdisk", "-q", path], input=b"label: dos\nstart=2048, type=c\n", **quiet)
        subprocess.run(["mkfs.fat", "-F", "32", "-s", "1", "--offset", "2048", path, str((131072 - 2048) // 2)], **quiet)
        fat = f"{path}@@1M"
        for folder in ("X16", "X16/sub", "X16/empty"):
            subprocess.run(["mmd", "-i", fat, f"::{folder}"], **quiet)
        for file, data in files.items():
            (self.work / f"{name}.file").write_bytes(data)      # own name: cards are made in parallel
            subprocess.run(["mcopy", "-i", fat, self.work / f"{name}.file", f"::X16/{file}"], **quiet)
        return path

    def rows(self):
        """What the overlay shows: the window set in M2M's registers."""
        csr, xy, size = (ctypes.c_uint * 8).in_dll(self.q, "t_reg")[:3]
        if not csr & constant("M2M$CSR_OSM"):
            return []
        chars = (ctypes.c_uint * 4096).in_dll(self.q, "t_screen")
        return ["".join(CP437.get(c, chr(c) if 32 <= c < 127 else " ") for c in chars[(y + (xy & 255)) * 40 + (xy >> 8):][:size >> 8]) for y in range(size & 255)]

    def screen(self):
        return "\n".join(self.rows())

    def steps(self, n):
        if self.q.t_steps(n):
            sys.exit(f"{self.name}: {self.case}: the firmware stopped\n{self.screen()}\n{ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(self.q, 't_log')))[-400:].decode(errors='replace')}")

    def wait(self, what, limit=400):
        """Until this text is in the window."""
        for _ in range(limit):
            if what in self.screen():
                return self.steps(300000)
            self.steps(300000)
        log = ctypes.string_at(ctypes.addressof(ctypes.c_char.in_dll(self.q, "t_log")))
        sys.exit(f"{self.name}: {self.case}: '{what}' does not come\n{self.screen()}\n{log[-600:].decode(errors='replace')}")

    def key(self, name, times=1):
        for _ in range(times):
            self.uint("t_keys").value = constant(f"M2M$KEY_{name}")
            self.steps(100000)
            self.uint("t_keys").value = 0
            self.steps(600000)

    def show(self, title):
        if "--show" in sys.argv:
            print(f"--- {title}\n{self.screen()}\n")

    def line(self, what):
        found = [r for r in self.rows() if what in r]
        self.check(len(found) == 1, f"{len(found)} lines with '{what}'")
        return found[0].strip("|") if found else ""
