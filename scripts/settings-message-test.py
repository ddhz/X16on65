#!/usr/bin/env python3
"""Run the whole firmware in QNICE's emulator with good, missing and wrong settings files on the tray card: the page of X16_CFG_CHECK.

Usage: source scripts/env.sh; python3 scripts/settings-message-test.py [--show]    (8 s; first make_rom.sh, docs/building.md; --show prints the page)

What is real and what is a model: scripts/shell_emu.py. Everything goes into sim/build/settings-message/.
       python3 scripts/settings-message-test.py --zip FILE    takes the good settings files from a download (scripts/make-release.py)
Also: a CPU chosen in the menu is still there after the next power-on, if and only if the menu's file is good.
"""
import multiprocessing
import os
import re
import subprocess
import sys
import zipfile
from concurrent.futures import ProcessPoolExecutor

sys.dont_write_bytecode = True
from qnice_emu import constant, root
from shell_emu import Shell, cfg_file, groups

shell = Shell("settings-message-test", "settings-message")
check, uint, rows, screen, steps, wait, key, show, line = (getattr(shell, n) for n in "check uint rows screen steps wait key show line".split())

TITLE = "Settings will not be saved"
NVRAM = re.search(r'^constant X16_NVRAM_NAME\s*:.*?"([^"]*)"', (root / "CORE/vhdl/globals.vhd").read_text(encoding="utf-8"), re.M)[1]
cfg, nvram = cfg_file.rsplit("/", 1)[1], NVRAM.rsplit("/", 1)[1]
size = len(groups)
good_cfg, good_nvram = b"\xff" * size, bytes(88) + b"\xff"
if "--zip" in sys.argv[1:]:
    with zipfile.ZipFile(sys.argv[sys.argv.index("--zip") + 1]) as z:
        members = {n.split("/", 1)[1]: n for n in z.namelist()}
        good_cfg, good_nvram = (z.read(members[f"X16/{n}"]) for n in (cfg, nvram))
rom = bytes(range(256)) * 4
KEYBOARD = constant("M2M$CSR_KBD")


def csr():
    return uint("t_reg").value                                      # register 0


def content(image, file):
    return subprocess.run(["mtype", "-i", f"{image}@@1M", f"::X16/{file}"], check=True, stdout=subprocess.PIPE).stdout


def start(image, bad):
    """Power on; `bad`: the files the page must name, none = no page at all."""
    shell.start(image)
    if not bad:
        for _ in range(300):                                        # 30 million, as cartridge-menu-test.py
            steps(100000)
            if rows():
                check(False, "something appears although both files are good")
                key("SPACE")
                break
    else:
        wait(TITLE)
        if shell.case in ("no menu file", "no X16 file", "both missing"):
            show(shell.case)
        for path in (cfg_file, NVRAM):
            named = [r for r in rows() if path in r]
            check(len(named) == (path in bad), f"{path} is named {len(named)} times")
        check(len(rows()) == 30 and all(len(r) == 40 and r[0] + r[-1] == "||" for r in rows()[1:-1]), "the text runs into the frame")
        check(not csr() & KEYBOARD, "the X16 gets the keys behind the page")
        for other in ("RETURN", "HELP", "RUNSTOP"):
            key(other)
            check(TITLE in screen(), f"{other} closes the page")
        key("SPACE")
        steps(20000000)
        check(rows() == [], "the page is still there after Space")
    check(csr() & KEYBOARD, "the X16 has no keyboard")


def cpu():
    """The CPU the menu shows. The menu stays open"""
    key("HELP")
    wait("Close Menu")
    return line("CPU:").split(":")[1].strip()


def choose_65c02():
    """In the open main menu, cursor on its first line; then close it, which saves."""
    order = [r for r in rows()[1:-1] if r.strip("| -") and not r.strip("|").startswith("--")]
    at = {n: i for i, r in enumerate(order) for n in ("HDMI: 7", "CPU:") if n in r}
    key("DOWN", at["CPU:"] - at["HDMI: 7"])
    key("RETURN")
    wait("From next X16 reset")
    key("DOWN")
    key("RETURN")
    key("DOWN")
    key("RETURN")
    wait("Cartridge:")
    check(line("CPU:").split(":")[1].strip() == "65C02", "65C02 not chosen")
    key("HELP")
    steps(20000000)
    check(rows() == [], "the menu is still open")


cases = [
    ("both good", {cfg: good_cfg, nvram: good_nvram}, []),
    ("no menu file", {nvram: good_nvram}, [cfg_file]),
    ("no X16 file", {cfg: good_cfg}, [NVRAM]),
    ("both missing", {}, [cfg_file, NVRAM]),
    ("menu file one byte too long", {cfg: good_cfg + b"\xff", nvram: good_nvram}, [cfg_file]),
    ("menu file one byte too short", {cfg: good_cfg[1:], nvram: good_nvram}, [cfg_file]),
    ("menu file empty", {cfg: b"", nvram: good_nvram}, [cfg_file]),
    ("only an old menu file", {"x16cfg10": b"\xff" * 42, nvram: good_nvram}, [cfg_file]),
    ("X16 file one byte too long", {cfg: good_cfg, nvram: good_nvram + b"\0"}, [NVRAM]),
    ("X16 file one byte too short", {cfg: good_cfg, nvram: good_nvram[1:]}, [NVRAM]),
    ("X16 file 64 KB too long", {cfg: good_cfg, nvram: good_nvram + bytes(65536)}, [NVRAM]),
]


def run(number):
    """One card, in a process of its own: a copy of the emulator. Returns the errors"""
    name, files, bad = cases[number]
    shell.case = name
    image = shell.card(f"card{number}.img", {"rom.bin": rom, **files})
    start(image, bad)
    check(cpu() == "65C816", "the default CPU is not shown")
    choose_65c02()
    for file, data in files.items():
        now = content(image, file)
        if file == cfg and cfg_file not in bad:
            check(len(now) == size and set(now) <= {0, 1}, f"{file} not saved: {now.hex()}")
        else:
            check(now == data, f"{file} has changed")

    shell.case = f"{name}, second start"
    start(image, bad)
    expected = "65C816" if cfg_file in bad else "65C02"
    found = cpu()
    check(found == expected, f"the menu shows {found}, expected {expected}")
    return shell.errors, uint("t_bad").value


with ProcessPoolExecutor(min(6, os.cpu_count() or 1), multiprocessing.get_context("fork")) as pool:
    for errors, wrong in pool.map(run, range(len(cases))):
        shell.errors += errors
        uint("t_bad").value += wrong
shell.finish()
