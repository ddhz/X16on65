# Building X16/65

You need this only to change the core. To use it, take the download and its `README.md`.

Everything here was used on Linux. The versions of all tools and components: `VERSIONS.md`.

## What is where

| Folder | Content |
|---|---|
| `CORE/vhdl/`, `CORE/rtl/` | the port: clocks, resets, keyboard, joysticks, mouse, cartridges, SDRAM, menu. Adapted files say so at their beginning |
| `CORE/m2m-rom/` | the firmware: menu, file browser, saving. It runs on QNICE, the small computer inside MiSTer2MEGA65 |
| `CORE/x16_mister/` | submodule: the X16 core for MiSTer, unchanged |
| `M2M/` | the MiSTer2MEGA65 framework, only the files that this core uses, with the changes of `patches/` already applied. `M2M/QNICE/` is a submodule |
| `sim/`, `scripts/` | testbenches; build, tests, packaging |

## Tools

| Tool | For |
|---|---|
| Vivado 2022.2 | the bitstream; some of the testbenches |
| mega65-tools (`coretool`) | the `.cor` file |
| oss-cad-suite (GHDL, Verilator) | most testbenches |
| cc65 (`ca65`, `ld65`) | test programs of the testbenches |
| gcc, make, Python 3, bash, dosfstools, mtools, sfdisk | firmware and tests |

`source scripts/env.sh` puts the tools on the PATH of the present shell. It looks in `$X16_TOOLS/<tool>/<version>/`, by default in the folder `tools` of
your home folder. If yours are elsewhere, set `VIVADO_DIR`, `MEGA65_TOOLS_DIR`, `OSS_CAD_SUITE_DIR` and `CC65_DIR` first.

## Once, after cloning

```bash
git submodule update --init --recursive
cd M2M/QNICE/tools && yes '' | ./make-toolchain.sh; cd ../../..
```

With a recent gcc the second command shows errors for `vasm` and for the QNICE emulator. They do not matter: only `M2M/QNICE/assembler/` and
`M2M/QNICE/monitor/` are needed.

## Firmware

```bash
source scripts/env.sh
cd CORE/m2m-rom && PATH="$PWD/../../scripts/shims:$PATH" ./make_rom.sh; cd ../..
```

It writes `m2m-rom.rom`. Vivado also runs it before the synthesis. `scripts/shims/xclip` does nothing: without it the script fails on a computer without a display.

## Build

Optional, about one minute: find missing files and wrong ports before the long run.

```bash
cd CORE; vivado -mode batch -nojournal -log vivado-elab.log -source ../scripts/elaborate.tcl -tclargs R6; cd ..
```

The bitstream, 6 minutes or more:

```bash
scripts/build.sh R6
git checkout -- CORE/CORE-R6.xpr        # Vivado rewrites it. Not if you have changed it yourself
```

**Board R5**: the same commands with `R5` instead of `R6`, and `r5` instead of `r6`. Nobody has run the result on an R5 yet, and its menu says so. One build after the other: both
write the firmware's files.

The two cores differ in the top file (`M2M/vhdl/top_mega65-r5.vhd`, equal to the R6's but for the board's name), the pins (`M2M/MEGA65-R5.xdc`, the same as the R6's) and
the texts of the menu (`CORE/vhdl/board_r5.vhd`). A new source file goes into both project files, `CORE-R5.xpr` and `CORE-R6.xpr`.


- Result: `CORE/CORE-R6.runs/impl_1/mega65_r6.bit`, with its reports beside it.
- `timing_summary.txt` must say "All user specified timing constraints are met."
- One critical warning is expected, `Synth 8-5550`. The end of the log counts any other.
- The lines `sd-io:` and `sdram-io:` show the timing at the pins of the SD card and the SDRAM.
- Never install the result on another board: R6 means R6 and R6A, R5 only R5. An R4 could be damaged.

## Package

```bash
coretool -B x16.cor --bit CORE/CORE-R6.runs/impl_1/mega65_r6.bit --target mega65r6 --bit-name "X16/65" --bit-version "my-build"
scripts/make-config.sh                  # the two empty settings files, into CORE/CORE-R6.runs/impl_1/
```

Or the complete ZIP, as for a release: `python3 scripts/make-release.py 1.0-mine`. For the R5, add `--board r5`. It wants a clean checkout, a bitstream of exactly this commit, and the X16's ROM,
only to make sure that nothing of it gets into the ZIP. The R5's ZIP also holds `docs/testing-r5.md` and the memory test `RAMTEST.PRG`, which needs cc65.

## Tests

The X16's ROM is not in this repository. Tests that need it take the file named in `$X16_ROM`, or else `rom.bin` in the root of the repository, which
git ignores. `README.md` says where to get the right one.

**Testbenches**: `scripts/sim.sh tb <name>`, for example `scripts/sim.sh tb bank`. Options: the beginning of `scripts/sim.sh`. What is tested: the beginning of each
file `sim/tb/tb_<name>`.

| | |
|---|---|
| Without the ROM | `bank`, `clk`, `debounce`, `hdmireset`, `headphones`, `keyboard`, `machine`, `main`, `rtc`, `sd`, `sdram`, `sdram_chip` |
| With the ROM | `boot`, `cart`, `dos`, `mouse`, `pad`, `sound`, `type` |
| Always in Vivado's simulator | `clk`, `debounce`, `hdmireset`, `headphones`, `main`. The others use Verilator |

Most take less than 3 minutes, `dos` and `cart` about 10, `main` about 20. `scripts/mk-sd-image.sh` makes the SD card images for `sd` and `dos`; `sim.sh` runs it by itself.

**Firmware**: these run the real firmware in QNICE's emulator, after `make_rom.sh`, in a few seconds each. No ROM is needed.

```bash
python3 scripts/cartridge-menu-test.py
python3 scripts/headphones-test.py
python3 scripts/help-pages-test.py
python3 scripts/nvram-save-test.py
python3 scripts/settings-message-test.py
```

With `X16_BOARD=r5` in front, they and `check-menu.py` take the R5's texts.

## Changes

- **Menu** (`CORE/vhdl/config.vhd`): a menu line is a bit number, and M2M checks nothing. After a change run `python3 scripts/check-menu.py`, and give the settings file
  a new name (`X16_CFG_NAME`): an old file would switch other lines. `README.md` names this file too.
- **A new X16 source file**: into the list `x16_sources` in `scripts/sim.sh`, then run `scripts/project-files.tcl` (see its beginning).
- **The framework**: `patches/` has each of our changes with its reason, so that they can be applied to a newer MiSTer2MEGA65.
