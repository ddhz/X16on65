#!/usr/bin/env python3
"""Run the whole firmware in QNICE's emulator: M2M's menu and file browser with our settings, for the line "Cartridge".

Usage: source scripts/env.sh; python3 scripts/cartridge-menu-test.py [--show]    (first make_rom.sh, docs/building.md; --show prints the screens)

What is real and what is a model: scripts/shell_emu.py. Everything goes into sim/build/cartridge-menu/.
"""
import ctypes
import sys

sys.dont_write_bytecode = True
from shell_emu import Shell, cfg_file, groups

shell = Shell("cartridge-menu-test", "cartridge-menu")
q, card, check, uint, rows, screen, steps, wait, key, show, line = (
    getattr(shell, n) for n in "q card check uint rows screen steps wait key show line".split())

good = b"CX16" + bytes(3000)
cfg = cfg_file.rsplit("/", 1)[1]
image = card("card.img", {"rom.bin": bytes(range(256)) * 4, "x16nvram": bytes(88) + b"\xff", cfg: b"\xff" * len(groups), "game.crt": good, "mega65.rom": bytes(5000),
                          "c64.crt": b"C64 CARTRIDGE   " + bytes(500), "readme.txt": b"x", "sub/other.crt": good + b"1"})
def browse():
    """Main menu -> browser"""
    key("RETURN")
    wait("<None>")
    return [r.strip("| ") for r in rows()[1:-1] if r.strip("| ")]


def in_menu(name, emptied):
    """Back in the menu, which shows this file and no mark; the slot has been emptied so often."""
    wait("Cartridge:")
    check(line("Cartridge:").rstrip() == f" Cartridge:{name}", f"the line is '{line('Cartridge:')}'")
    check(uint("t_cart_empty").value == emptied, f"slot emptied {uint('t_cart_empty').value} times, expected {emptied}")
    bit = (ctypes.c_uint * 16).in_dll(q, "t_cfm")[37 // 16] >> 37 % 16 & 1
    check(bit == 0, "the line's bit is set")


shell.start(image)
steps(30000000)

shell.case = "menu"
key("HELP")
wait("Close Menu")
show("main menu")
check(line("Cartridge:").rstrip() == " Cartridge:<None>", "empty slot")
check(line("CPU:").rstrip() == " CPU: 65C816", "CPU")
check(line("Headphones:").rstrip() == " Headphones: -30 dB", "headphones")
check("inserted" not in screen(), "the old menu line")
empty0 = uint("t_cart_empty").value

shell.case = "CPU submenu"
# The cursor starts on "HDMI" and jumps over empty lines and separators
order = [r for r in rows()[1:-1] if r.strip("| -") and not r.strip("|").startswith("--")]
position = {n: i for i, r in enumerate(order) for n in ("HDMI: 7", "CPU:", "Cartridge:") if n in r}
key("DOWN", position["CPU:"] - position["HDMI: 7"])
key("RETURN")
wait("From next X16 reset")
show("CPU submenu")
key("DOWN")
key("RETURN")
key("DOWN")
key("RETURN")
wait("Cartridge:")
check(line("CPU:").rstrip() == " CPU: 65C02", "65C02 chosen")

shell.case = "browser"
key("DOWN", position["Cartridge:"] - position["CPU:"])
entries = browse()
show("browser")
check(entries == ["<None>", "<..>", "<empty>", "<sub>", "c64.crt", "game.crt", "mega65.rom", "rom.bin"], f"entries {entries}")

shell.case = "Run/Stop, empty slot"
key("RUNSTOP")
in_menu("<None>", empty0)

shell.case = "a good file"
browse()
key("DOWN", 5)
key("RETURN")
in_menu("game.crt", empty0)
show("cartridge loaded")
check(uint("t_cart_bytes").value == len(good), f"{uint('t_cart_bytes').value} bytes loaded")

shell.case = "Run/Stop keeps the cartridge"
browse()
key("RUNSTOP")
in_menu("game.crt", empty0)
check(uint("t_cart_status").value == 3, "status")

shell.case = "menu closed and opened again"
key("HELP")
check(rows() == [], "the menu is still open")
steps(20000000)                                        # it saves its settings
key("HELP")
in_menu("game.crt", empty0)

shell.case = "<None> ejects"
browse()
key("UP", 5)
key("RETURN")
in_menu("<None>", empty0 + 1)
show("ejected")
check(uint("t_cart_status").value == 0, "status")

shell.case = "<None> with an empty slot"
browse()
key("RETURN")
in_menu("<None>", empty0 + 1)

shell.case = "a file in a folder, ejected from there"
browse()
key("DOWN", 3)
key("RETURN")
wait("other.crt")
show("folder")
check([r.strip("| ") for r in rows()[1:4]] == ["<None>", "<..>", "other.crt"], "entries of the folder")
key("DOWN", 2)
key("RETURN")
in_menu("other.crt", empty0 + 1)
browse()
key("UP", 2)
key("RETURN")
in_menu("<None>", empty0 + 2)

shell.case = "back up to the first folder, then an empty one"
browse()
key("DOWN")
key("RETURN")
wait("game.crt")
key("UP")
key("RETURN")
steps(3000000)
check([r.strip("| ") for r in rows()[1:4]] == ["<None>", "<..>", ""], "entries of the empty folder")
key("DOWN")
key("RETURN")
wait("game.crt")

for down, name, message in ((2, "c64.crt", "For the C64, not X16"), (4, "mega65.rom", "Not an X16 cartridge")):
    shell.case = f"wrong file {name}"
    at = [r.strip("| ") for r in rows()[1:9]]
    key("UP", 10)
    key("DOWN", at.index(name))
    key("RETURN")
    wait(message)
    show(name)
    key("SPACE")
    wait("game.crt")
key("RUNSTOP")
steps(3000000)
in_menu("<None>", empty0 + 2)

shell.finish()
