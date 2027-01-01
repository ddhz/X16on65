#!/usr/bin/env python3
"""Run the whole firmware in QNICE's emulator and read the pages of the menu line "Help" as the user does.

Usage: source scripts/env.sh; python3 scripts/help-pages-test.py [--show]    (first make_rom.sh, docs/building.md; --show prints the menu and each page)

What is real and what is a model: scripts/shell_emu.py. Not covered: config.vhd's own logic, which hands out the pages
(the model takes the strings from the file). Everything goes into sim/build/help-pages/.
"""
import ctypes
import subprocess
import sys

sys.dont_write_bytecode = True
import config_vhd
from shell_emu import Shell, cfg_file, groups

shell = Shell("help-pages-test", "help-pages")
q, card, check, rows, screen, steps, wait, key, show, line = (getattr(shell, n) for n in "q card check rows screen steps wait key show line".split())

cfg = cfg_file.rsplit("/", 1)[1]
image = card("card.img", {"rom.bin": bytes(1024), "x16nvram": bytes(88) + b"\xff", cfg: b"\xff" * len(groups)})
HELP = [i for i, g in enumerate(groups) if g & 0x2000]
pages = [config_vhd.string(n).split(r"\n")[:-1] for n in config_vhd.help_pages()[1]]
name = config_vhd.string("X16_NAME")


def flags():
    """The menu's bits in M2M's registers: what the core sees"""
    bits = (ctypes.c_uint * 16).in_dll(q, "t_cfm")
    return [bits[i // 16] >> i % 16 & 1 for i in range(len(groups))]


def on_page(n):
    """This page, whole and nothing else, inside its frame"""
    shell.case = f"page {n + 1}"
    now = rows()
    check(len(now) == 30 and all(len(r) == 40 and r[0] + r[-1] == "||" for r in now[1:-1]), "the text runs into the frame")
    expected = [t.ljust(38) for t in pages[n]]
    expected += [" " * 38] * (28 - len(expected))
    check([r[1:-1] for r in now[1:-1]] == expected, "the screen does not show the text of config.vhd")


def open_help():
    """From the menu, with the cursor on "Help" """
    key("RETURN")
    steps(3000000)


shell.start(image)
steps(30000000)
check(rows() == [], "something appears at the start")

shell.case = "menu"
key("HELP")
wait("Close Menu")
show("main menu")
menu, before = rows(), flags()
check(len(HELP) == 1, f"help lines: {HELP}")
check(menu[1].strip("| ") == name, f"the headline is not '{name}'")
key("UP")                                       # from the first line to the last one, "Close Menu"
key("UP")
open_help()
on_page(0)
key("LEFT")
on_page(0)
for n in range(len(pages)):
    on_page(n)
    show(shell.case)
    key("RIGHT")
on_page(len(pages) - 1)
for n in reversed(range(len(pages) - 1)):
    key("LEFT")
    on_page(n)

for leave in ("SPACE", "RUNSTOP"):
    shell.case = f"{leave} back to the menu"
    key(leave)
    steps(3000000)
    check(rows() == menu, "the menu has changed")
    check(flags() == before, "the menu's settings have changed")
    open_help()
    on_page(0)                                  # the cursor is still on "Help"
key("SPACE")

shell.case = "menu closed"
key("HELP")
steps(20000000)
check(rows() == [], "the menu is still open")
check(flags() == before, "the menu's settings have changed")
data = subprocess.run(["mtype", "-i", f"{image}@@1M", f"::X16/{cfg}"], check=True, stdout=subprocess.PIPE).stdout
check(data[0] == 0xFF or list(data) == before, f"wrong settings saved: {data.hex()}")
shell.finish()
