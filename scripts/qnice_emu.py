"""The real firmware, CORE/m2m-rom/m2m-rom.out, in QNICE's emulator, for the tests of its routines (scripts/*-test.py).

The emulator is compiled from a copy of M2M/QNICE/emulator in the test's folder under sim/build/. The test gives a piece of C with
its own access_memory(): the framework's registers and devices, in front of the emulator's qnice_memory().
"""
import ctypes
import re
import shutil
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent.parent
rom = root / "CORE/m2m-rom"

RUN = r"""
/* runs until HALT; returns 0, or 1 after too many instructions */
int t_run(unsigned int pc) {
  long n = 0;
  write_register(PC, pc);
  while (!execute()) if (++n > 5000000) return 1;
  return 0;
}
"""


def constant(name):
    text = (root / "M2M/rom/sysdef.asm").read_text()
    return int(re.search(rf"^{re.escape(name)}\s+\.EQU\s+(0x[0-9A-Fa-f]+)", text, re.M)[1], 16)


def symbols():
    """Label table at the end of the listing."""
    text = (rom / "m2m-rom.lis").read_text(errors="replace")
    return {m[1]: int(m[2], 16) for m in re.finditer(r"([\w$]+)\s*:\s*0x([0-9A-F]{4})\b", text)}


def build(work, driver, defines):
    """Compile the emulator with `driver` in the empty folder `work` and load the firmware. defines: C macro -> constant of sysdef.asm.
    Returns the library and the firmware's labels."""
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    for f in [*(root / "M2M/QNICE/emulator").glob("*.[ch]"), root / "M2M/QNICE/dist_kit/sysdef.h"]:
        shutil.copy(f, work)
    source = (work / "qnice.c").read_text()
    head = "unsigned int access_memory(unsigned int address, unsigned int operation, unsigned int value) {"
    assert source.count(head) == 1, "qnice.c has changed"
    source = source.replace("../dist_kit/sysdef.h", "sysdef.h").replace(head, "unsigned int access_memory(unsigned int, unsigned int, unsigned int);\n"
                            + head.replace("access_memory", "qnice_memory"))
    halt = 'printf("HALT instruction executed at address %04X.\\n\\n", debug_address);'     # after every call: too much text
    assert source.count(halt) == 1, "qnice.c has changed"
    source = source.replace(halt, "")
    (work / "qnice.c").write_text(source + driver + RUN)
    sd = (work / "sd.c").read_text()
    write = "fwrite(sd_data, SD_SECTOR_SIZE, 1, image);"
    assert sd.count(write) == 1, "sd.c has changed"
    sd = sd.replace(write, write + " fflush(image); t_writes++;").replace("FILE *image", "int t_writes;\nFILE *image", 1)
    (work / "sd.c").write_text(sd)
    cmd = ["gcc", "-O2", "-w", "-fcommon", "-shared", "-fPIC", "-Dmain=qnice_main", "-DUSE_SD", "-DUSE_UART", "-DUSE_TIMER",
           *(f"-D{macro}={constant(name)}" for macro, name in defines.items()),
           "qnice.c", "uart.c", "sd.c", "timer.c", "-lpthread", "-o", "qnice.so"]
    subprocess.run(cmd, cwd=work, check=True)
    q = ctypes.CDLL(str(work / "qnice.so"))
    assert q.load_binary_file(str(rom / "m2m-rom.out").encode()) == 0
    return q, symbols()
