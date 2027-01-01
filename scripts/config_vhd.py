"""Read the strings of CORE/vhdl/config.vhd, for check-menu.py and shell_emu.py.

A string is made of literals and of other string constants, joined with "&": the core's name and version are written once.
Some differ from board to board: they come from the board_*.vhd that the project file CORE/CORE-<board>.xpr names. The board: environment
variable X16_BOARD, by default r6.
"""
import os
import re
from pathlib import Path

root = Path(__file__).resolve().parent.parent
source = (root / "CORE/vhdl/config.vhd").read_text(encoding="utf-8")
code = re.sub(r"--.*", "", source)          # no string in the parts read here contains "--"
board = os.environ.get("X16_BOARD", "r6").lower()


def board_strings():
    """The board's package, as its project file chooses it"""
    project = root / f"CORE/CORE-{board.upper()}.xpr"
    names = re.findall(r'Path="\$PPRDIR/vhdl/(board_\w+\.vhd)"', project.read_text(encoding="utf-8")) if project.is_file() else []
    if names != [f"board_{board}.vhd"]:
        raise ValueError(f"{project.name} must exist and name board_{board}.vhd, and no other board's: {names}")
    return re.sub(r"--.*", "", (root / "CORE/vhdl" / names[0]).read_text(encoding="utf-8"))


strings = code + board_strings()


def expression(text):
    """The value of "literal" & CONSTANT & ..."""
    value, rest = "", text
    while True:
        m = re.match(r'\s*(?:"([^"]*)"|(\w+))\s*(&|$)', rest)
        if not m:
            raise ValueError(f"config.vhd: not a string: {rest.strip()[:60]}")
        value += string(m[2]) if m[2] else m[1]
        rest = rest[m.end():]
        if m[3] == "":
            return value


def string(name):
    """The value of a string constant."""
    m = re.search(rf'^\s*constant {name}\s*:\s*string\s*:=((?:[^";]|"[^"]*")*);', strings, re.M)
    if not m:
        raise ValueError(f"config.vhd: no string {name} (nor in board_{board}.vhd)")
    return expression(m[1])


def number(name):
    return int(re.search(rf"^constant {name}\s*: natural := (\d+);", code, re.M)[1])


def help_pages():
    """WHS: for each array element, the names of its pages. Raises ValueError if the table does not fit the strings."""
    order = [n.strip() for n in re.search(r"^constant WHS_DATA\s*: string :=(.*?);", code, re.S | re.M)[1].split("&")]
    starts = {m[1]: re.sub(r"\s+", "", m[2]) for m in re.finditer(r"^constant (\w+)_START\s*: natural :=(.*?);", code, re.M | re.S)}
    for before, name in zip([None] + order, order):
        expected = f"{before}_START+{before}'length" if before else "0"
        if starts.get(name) != expected:
            raise ValueError(f"config.vhd: {name}_START is {starts.get(name)}, expected {expected}")
    table = re.search(r"^constant WHS\s*: WHS_RECORD_ARRAY_TYPE := \((.*?)^\);", code, re.S | re.M)[1]
    records = re.findall(r"(\d+)\s*=>\s*\(page_count\s*=>\s*(\d+),\s*page_start\s*=>\s*\(([^)]*)\),\s*page_length\s*=>\s*\(([^)]*)\)\)", table)
    pages = []
    for number_, count, start, length in records:
        names = {i: n for i, n in re.findall(r"(\d+)\s*=>\s*(\w+)_START", start)}
        if names != {i: n for i, n in re.findall(r"(\d+)\s*=>\s*(\w+)'length", length)}:
            raise ValueError(f"config.vhd: WHS({number_}): starts and lengths of different pages")
        if int(number_) != len(pages) or list(names) != [str(i) for i in range(int(count))]:
            raise ValueError(f"config.vhd: WHS({number_}): numbers or page_count wrong")
        pages.append([names[str(i)] for i in range(int(count))])
    if len(pages) != number("WHS_RECORDS") or max(map(len, pages)) > number("WHS_MAX_PAGES"):
        raise ValueError("config.vhd: WHS_RECORDS or WHS_MAX_PAGES does not fit WHS")
    if sorted(n for p in pages for n in p) != sorted(order):
        raise ValueError("config.vhd: WHS and WHS_DATA do not have the same pages")
    return pages
