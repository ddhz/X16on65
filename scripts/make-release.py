#!/usr/bin/env python3
"""Make the download for users from a finished build: one ZIP with the core, the folder X16/ for the tray card and the documents.

Usage: source scripts/env.sh; python3 scripts/make-release.py <version> [--board r6|r5] [--source URL]
Output: CORE/CORE-<board>.runs/x16-65-<version>-<board>.zip (git-ignored); an older one of the same name is replaced.
A board that nobody has tested has "UNTESTED" in the names of the ZIP and the core, in the menu and in the texts, and a page for testers.
One board per ZIP, never two cores in one.

<version> is X16_VERSION of CORE/vhdl/config.vhd, or that with "-" and a word for a test, such as 1.0-test1: the file name and the texts
then say that it is a test version. --source: address of the public repository, needed for a release.
The X16's ROM must be at hand ($X16_ROM, by default rom.bin in the repository's root), to check that no part of it gets into the ZIP.

Refused, each with its reason: uncommitted changes; a bitstream of another board; an untested board's core whose menu, help pages or ZIP do
not say so, or a tested one's that do; a bitstream that scripts/build.sh did not make from exactly this commit, or older than
it; timing not met or not reported for this bitstream; a menu that check-menu.py finds wrong, or that has changed since an earlier release
(tag v*) without a new X16_CFG_NAME; a README.md that names another settings file or ROM; any part of the X16's ROM.
"""
import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

sys.dont_write_bytecode = True
config_vhd = None           # imported by main(), once the board is known
root = Path(__file__).resolve().parent.parent

# board: coretool's target, name for users, tested. False only leaves here once the board has passed all tests on a real machine
BOARDS = {"r6": ("mega65r6", "MEGA65 R6 and R6A", True), "r5": ("mega65r5", "MEGA65 R5", False)}
ROM_SHA256 = "b81654cc8c87ed96e3ffc7c8e7c312c9f3b7b870c7bb34de61e61eac931b819a"         # release R49
ROM_SIZE = 262144
DOCUMENTS = ["README.md", "KEYBOARD.md", "LICENSE", "AUTHORS", "VERSIONS.md", "docs/third-party-licences.md"]
TESTER_PAGE = "docs/testing-r5.md"          # only in the ZIP of the R5, with RAMTEST.PRG


def die(text):
    sys.exit(f"make-release: refused: {text}")


def git(*args):
    p = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True)
    if p.returncode:
        die(f"git {args[0]}: {p.stderr.strip()}")
    return p.stdout.rstrip()


def rom_part(data, rom):
    """Where a part of the ROM is in data, or None. Blocks of 1 KB: finds every piece of 2 KB or more, but for blocks that are nearly empty"""
    for at in range(0, len(rom), 1024):
        block = rom[at:at + 1024]
        if len(set(block)) >= 32 and block in data:
            return at
    return None


def check_repository():
    changes = git("status", "--porcelain", "--untracked-files=no").splitlines()
    changes += git("ls-files", "-o", "--exclude-standard", "CORE", "M2M").splitlines()
    if changes:
        die("uncommitted changes (after a build, Vivado's own in the .xpr: docs/building.md, \"Build\"):\n  " + "\n  ".join(changes))
    return git("rev-parse", "HEAD"), int(git("log", "-1", "--format=%ct"))


def check_bitstream(folder, board, commit, commit_time):
    bit = folder / f"mega65_{board}.bit"
    if not bit.is_file():
        die(f"no bitstream {bit}")
    # The header has the name of the top entity, and the end of the build in local time
    m = re.search(rb"a\x00.(\w+)[;\x00]", bit.read_bytes()[:512], re.S)
    if not m or m[1].decode() != f"mega65_{board}":
        die(f"{bit} is not a bitstream for the {board.upper()}: its design is {m[1].decode() if m else 'unknown'}")
    m = re.search(rb"c\x00\x0b(\d{4}/\d\d/\d\d)\x00d\x00\x09(\d\d:\d\d:\d\d)\x00", bit.read_bytes()[:512])
    if not m:
        die(f"no date in the header of {bit}")
    made = time.mktime(time.strptime(f"{m[1].decode()} {m[2].decode()}", "%Y/%m/%d %H:%M:%S"))
    if made < commit_time:
        die(f"the bitstream ({time.ctime(made)}) is older than the commit ({time.ctime(commit_time)}): build again")
    record = root / f"CORE/vivado-source-{board.upper()}.log"
    if not record.is_file():
        die(f"no {record.name}: the bitstream was not made by scripts/build.sh")
    source, changes, start = record.read_text().split()
    if source != commit or changes != "0":
        die(f"the last build was of commit {source[:7]} with {changes} uncommitted changes, this is {commit[:7]}: build again")
    if made < int(start):
        die("the bitstream is older than the last start of scripts/build.sh: that build did not finish")

    report = folder / "timing_summary.txt"
    text = report.read_text() if report.is_file() else die(f"no {report}")
    m = re.search(r"^\| Date +: (.*)$", text, re.M)
    if not m or time.mktime(time.strptime(m[1].strip())) < made:
        die("the timing report is older than the bitstream")
    m = re.search(r"Design Timing Summary.*?WNS\(ns\).*?\n[ -]+\n([^\n]+)", text, re.S)
    values = m[1].split() if m else []
    if len(values) != 12:
        die(f"no timing figures in {report}")
    slack = {n: float(values[i]) for n, i in (("WNS", 0), ("WHS", 4), ("WPWS", 8))}
    figures = ", ".join(f"{n} {v:+.3f} ns" for n, v in slack.items())
    if min(slack.values()) < 0 or "All user specified timing constraints are met." not in text:
        die(f"timing not met: {figures}")
    print(f"timing met: {figures}")
    return bit


def check_menu():
    """A settings file has one byte per menu line. An earlier release's file must not fit another menu"""
    def menu(source):
        code = re.sub(r"--.*", "", source)
        return [re.sub(r"\s+", " ", re.search(rf"^constant {n}\s*:.*?;", code, re.S | re.M)[0]) for n in ("OPTM_ITEMS", "OPTM_GROUPS")]

    name = config_vhd.string("X16_CFG_NAME")
    for tag in git("tag", "--list", "v*").split():
        old = git("show", f"{tag}:CORE/vhdl/config.vhd")
        if f'"{name}"' in old and menu(old) != menu(config_vhd.source):
            die(f"the menu has changed since {tag}, but the settings file is still {name}: new X16_CFG_NAME in config.vhd")


def check_untested(tested):
    """The core itself must say whether somebody has tested it on this board: headline, version line, every help page"""
    shown = {"the menu's headline": config_vhd.expression('" " & X16_NAME'), "CORENAME": config_vhd.string("CORENAME")}
    shown.update({f"help page {n}": config_vhd.string(n) for n in config_vhd.help_pages()[1]})
    for where, text in shown.items():
        if ("UNTESTED" in text) == tested:
            die(f"{where}: " + ("says UNTESTED, but this board is tested" if tested else "UNTESTED is missing (CORE/vhdl/board_*.vhd)"))


def texts(version, test, board, tested, board_name, cor, cfg, nvram, commit, url):
    """The two texts written here, for users"""
    note = "This is a TEST VERSION, not a release.\n\n" if test else ""
    if not tested:
        note += f"""UNTESTED: nobody has run this core on a board {board.upper()} yet.
Only for the {board_name}, at your own risk. What to try, what to
report and how to go back: {TESTER_PAGE}

"""
    card = f"""X16/65 {version}: the folder X16 for the SD card in the tray slot
{note and chr(10) + note.strip() + chr(10)}
FIRST INSTALLATION

1. Copy this folder, X16, to the top level of the SD card (FAT32) in the
   MEGA65's tray slot.
2. Copy your own X16 ROM into it, with the name rom.bin. It is not in this
   download: its KERNAL and BASIC are commercial code, which the X16 project
   may use for the X16. We have no licence to pass it on.
   The X16 project publishes it, in Release.R49.ROM.Image.zip:
   https://github.com/X16Community/x16-rom/releases/tag/r49
   The right one is release R49, {ROM_SIZE} bytes, SHA-256
   {ROM_SHA256}

The folder then contains:

   rom.bin    your copy of the X16's ROM
   {cfg:<8}   the settings of the core's menu
   x16nvram   the X16's own settings (its command MENU)

The core cannot create the last two files. If one is missing or has another
size, a page says so at the start, and those settings are not saved.
Leave the card in the slot: settings are saved to it.

UPDATE FROM AN OLDER VERSION

- Do NOT copy the whole folder: your settings would be lost.
- Do NOT overwrite x16nvram: it holds your X16 settings, and every version
  uses the same file.
- If {cfg} is not on your card yet, copy it. The menu then starts with
  its defaults: a new menu needs a new file. Older files x16cfg... are no
  longer used, you can delete them.
- If {cfg} is already there, leave it: it fits this version too.

BACK TO THE DEFAULTS

Copy the empty {cfg} (menu) or x16nvram (X16) from here again.
"""
    assert nvram == "x16nvram"
    if test:
        origin = "Its source code is not published.\nDo not pass it on.\n" if not url else f"Source code: {url}\nCommit: {commit}\n"
    else:
        origin = f"""The complete source code of this core, with the scripts that build it:

   {url}
   commit {commit}

   git clone {url}
   cd {url.rstrip('/').rsplit('/', 1)[-1]}
   git checkout {commit}
   git submodule update --init --recursive

How to build it: docs/building.md there.
"""
    source = f"""X16/65 {version} for the {board_name}

{note}File: {cor}

{origin}
Licence: GNU General Public License, version 3 (LICENSE). Parts are under
other licences: AUTHORS and docs/third-party-licences.md.
"""
    return card, source


def main():
    ap = argparse.ArgumentParser(description="Make the download for users, see the top of this script.")
    ap.add_argument("version")
    ap.add_argument("--board", default="r6")
    ap.add_argument("--source", metavar="URL", help="address of the public repository")
    args = ap.parse_args()
    version, board = args.version, args.board.lower()
    if board not in BOARDS:
        die(f"board {args.board}: only {', '.join(BOARDS)} so far")
    target, board_name, tested = BOARDS[board]
    # config_vhd reads the board's strings, and make-config.sh runs check-menu.py for the same board
    os.environ["X16_BOARD"] = board
    global config_vhd
    try:
        import config_vhd
    except ValueError as e:
        die(e)
    base = config_vhd.string("X16_VERSION")
    if not re.fullmatch(re.escape(base) + r"(-[A-Za-z0-9.]+)?", version):
        die(f"version {version}: the core says {base} (X16_VERSION in config.vhd); for a test, {base}-test1")
    test = version != base
    if not test and not args.source:
        die("a release needs --source, the address of the public repository")
    if args.source and not re.fullmatch(r"https://[\w./-]+", args.source):
        die(f"--source {args.source}: not an https address")
    for tool in ["coretool"] + ([] if tested else ["ca65", "ld65"]):
        if not shutil.which(tool):
            die(f"{tool} not found: source scripts/env.sh")

    commit, commit_time = check_repository()
    # ROADMAP.md is only in the working repository, whose commits nobody else can see
    if args.source and (root / "ROADMAP.md").exists():
        die("--source: this is the working repository, its commit is not in the public one. Build and package in the public one")
    runs = root / f"CORE/CORE-{board.upper()}.runs"
    bit = check_bitstream(runs / "impl_1", board, commit, commit_time)
    check_menu()
    check_untested(tested)

    rom_file = Path(os.environ.get("X16_ROM", root / "rom.bin"))
    rom = rom_file.read_bytes() if rom_file.is_file() else b""
    if hashlib.sha256(rom).hexdigest() != ROM_SHA256:
        die(f"{rom_file} is not the X16's ROM R49 (set X16_ROM): cannot check that the ZIP contains nothing of it")

    name = f"x16-65-{version}-{board}" + ("" if tested else "-UNTESTED")
    core_name = "X16/65" if tested else f"X16/65 {board.upper()} UNTESTED"      # shown by the MEGA65's core selection menu
    with tempfile.TemporaryDirectory(dir=runs) as tmp:
        folder = Path(tmp) / name
        folder.mkdir()
        cor = folder / f"{name}.cor"
        subprocess.run(["coretool", "-q", "-B", str(cor), "--bit", str(bit), "--target", target,
                        "--bit-name", core_name, "--bit-version", version], check=True)
        info = subprocess.run(["coretool", "-V", str(cor)], check=True, capture_output=True, text=True)
        if any(x not in info.stdout for x in (version, target, core_name)):
            die(f"coretool does not show name, version and board of the new core:\n{info.stdout}{info.stderr}")

        if subprocess.run(["bash", str(root / "scripts/make-config.sh"), str(folder / "X16")], stdout=subprocess.DEVNULL).returncode:
            die("make-config.sh failed: the menu or its settings file is wrong, see above")
        path = config_vhd.string("CFG_FILE")
        cfg = path.rsplit("/", 1)[1]
        files = {f.name: f.read_bytes() for f in (folder / "X16").iterdir()}
        if path != f"/X16/{cfg}" or files != {cfg: b"\xff" * config_vhd.number("OPTM_SIZE"), "x16nvram": bytes(88) + b"\xff"}:
            die(f"the settings files do not fit {path} and OPTM_SIZE in config.vhd")
        readme = (root / "README.md").read_text(encoding="utf-8")
        if set(re.findall(r"x16cfg\d+", readme)) != {cfg} or ROM_SHA256 not in readme:
            die(f"README.md does not name the settings file {cfg}, names another one, or has not the ROM's SHA-256")

        card, source = texts(version, test, board, tested, board_name, cor.name, cfg, "x16nvram", commit, args.source)
        # Line ends for every editor, Windows' too
        (folder / "X16/PUT YOUR ROM.BIN HERE.txt").write_text(card, encoding="ascii", newline="\r\n")
        (folder / "SOURCE.txt").write_text(source, encoding="ascii", newline="\r\n")
        for document in DOCUMENTS + ([] if tested else [TESTER_PAGE]):
            (folder / document).parent.mkdir(exist_ok=True)
            shutil.copyfile(root / document, folder / document)

        if not tested:
            program = folder / "x16-disk/RAMTEST.PRG"
            if program.parent.name not in (root / TESTER_PAGE).read_text(encoding="utf-8"):
                die(f"{TESTER_PAGE} does not name the folder of RAMTEST.PRG")
            program.parent.mkdir()
            subprocess.run(["ca65", str(root / "sim/programs/ramtest.s"), "-o", f"{tmp}/ramtest.o"], check=True)
            subprocess.run(["ld65", "-t", "none", f"{tmp}/ramtest.o", "-o", str(program)], check=True)

        out = Path(tmp) / f"{name}.zip"
        date = time.gmtime(commit_time)[:6]
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
            for f in sorted(p for p in folder.rglob("*") if p.is_file()):
                entry = zipfile.ZipInfo(str(f.relative_to(tmp)), date)
                entry.compress_type, entry.external_attr = zipfile.ZIP_DEFLATED, 0o100644 << 16
                z.writestr(entry, f.read_bytes())

        # Look at the finished ZIP, not at what was meant to go in
        with zipfile.ZipFile(out) as z:
            for entry in z.infolist():
                data = z.read(entry)
                if entry.filename.lower().endswith(("/rom.bin", ".rom")):
                    die(f"{entry.filename}: a ROM")
                at = rom_part(data, rom)
                if at is not None or (len(data) >= 16384 and data in rom):
                    die(f"{entry.filename} contains a part of the X16's ROM" + (f" (from ${at:05X})" if at is not None else ""))
                print(f"{len(data):9} {entry.filename}")
        final = runs / out.name
        os.replace(out, final)
    print(f"{final}\nSHA-256 {hashlib.sha256(final.read_bytes()).hexdigest()}")


if __name__ == "__main__":
    main()
