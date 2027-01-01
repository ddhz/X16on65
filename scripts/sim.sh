#!/usr/bin/env bash
# Run a testbench of sim/tb/.
#
# Usage: scripts/sim.sh tb <name> [--xsim] [simulation arguments, e.g. +CYCLES=1000]
#        scripts/sim.sh sources
#        scripts/sim.sh clean
#   tb      build and run sim/tb/tb_<name>.sv (or .vhd, below) in sim/build/<name>-<simulator>/. Exit status = the testbench's.
#           +C02 (testbenches with x16_machine, but not tb main): the X16 has its 65C02 instead of the 65C816; run folder <name>-c02-<simulator>.
#           Default: Verilator, with the VHDL CPUs converted to Verilog by GHDL. --xsim: Vivado's simulator on
#           the original VHDL, some 30 times slower, but it knows X and Z (Verilator has only 0 and 1).
#           A testbench in VHDL (tb_<name>.vhd) always runs in Vivado's simulator, --xsim or not, with
#           Xilinx's own unisim and xpm models. Same header, with `--` instead of `//`.
#   sources print the X16's source files, one per line: the CPUs' VHDL in compile order, then the rest. Those of the 65C02, but not its
#           wrapper, belong into a VHDL library of their own, `mj65c02`.
#           scripts/project-files.tcl puts the same list into the Vivado project.
#   clean   delete sim/build/.
#
# The header of a testbench says what it needs (paths from the repository root):
#   // sim-deps: <file>...                      sources, dependencies first. Our own .vhd files: for Verilator GHDL converts the
#                                               last one (file name = entity name) with all it uses, no xpm or unisim;
#                                               `@cpu` = the P65C816 (VHDL);
#                                               `@x16` = all of x16_machine: @cpu, the 65C02, VERA, YM2151 and the rest
#   // sim-entities: <name>...                  for Verilator: convert these VHDL entities instead of the last file's only
#   // sim-program: <file>.s <file>.cfg <cpu>   assembled with ca65/ld65 into <file>.hex, one byte per line,
#                                               in the run folder
#   // sim-cart: <name>.crt <name>.bin ...     test cartridges, made by scripts/mk-cart.py from the assembled program (sim-program:)
#   // sim-rom: <name>                          the X16 ROM, linked under this name in the run folder. Taken from
#                                               $X16_ROM, by default rom.bin in the repository's root
#   // sim-sd: <image>...                       SD card images of scripts/mk-sd-image.sh (sd.img, sd2.img), linked in the run
#                                               folder; made if missing or older than that script or ramtest.s. After a run that passes,
#                                               scripts/check-sd-image.sh (fsck.fat) checks every sd-out*.img the testbench wrote,
#                                               and that the files it wrote as sd-out<x>@<name> are in sd-out<x>.img, identical
#   // sim-xelab: <option>...                   more options for xelab. `-debug typical` gets round a crash of its optimiser
#   // sim-parts: <n>                          independent parts, run at the same time with +PART=1 ... +PART=n (Verilator;
#                                               xsim, or a +PART given by hand: one run). Logs: run-<part>.log
# A testbench reports failure with $fatal (VHDL: `severity failure`).
#
# Prerequisites: `source scripts/env.sh`; submodule CORE/x16_mister checked out.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/sim/build"
upstream="$root/CORE/x16_mister"
cpu_dir="$upstream/rtl/cpu/65C816_x16"
cpu_vhdl=()
for f in P65816_pkg BCDAdder AddSubBCD ALU AddrGen MCode P65C816 p65c816_wrap; do cpu_vhdl+=("$cpu_dir/$f.vhd"); done

# The 65C02: order as in upstream's X16.qsf. Its entity names clash with the P65C816's, hence its own library; the wrapper is outside it.
c02_dir="$upstream/rtl/cpu/mj65c02"
c02_vhdl=()
for f in datapath/{alu,ar,hi,lo,mr,pc,sp,sr,xr,yr,zp,datapath} control/{microcode_6502,microcode_65c02,control} cpu_65c02; do
   c02_vhdl+=("$c02_dir/$f.vhd")
done
c02_wrap="$c02_dir/mj65c02_wrap.vhd"

# Everything x16_machine.sv instantiates, except the CPUs (paths from the repository root).
# VERA's palette_ram and sprite_ram are the real ones, in spite of their folder's name.
x16_sources=()
for f in rtl/rom_banks.sv rtl/lowram_bram.sv rtl/via65c22.sv rtl/smc_x16.sv rtl/ps2_to_smc_bridge.sv rtl/wai_shim.sv \
         rtl/x16_periph.sv \
         IKAOPM-main/src/IKAOPM.v \
         IKAOPM-main/src/IKAOPM_modules/IKAOPM_{acc,eg,lfo,noise,op,pg,primitives,reg,timer,timinggen}.v \
         vera/fpga/source/{addr_data,mult_accum,main_ram,dpram,reset_sync,vram_if}.v \
         vera/fpga/source/sim/{palette_ram,sprite_ram}.v \
         vera/fpga/source/graphics/{composer,layer_line_buffer,layer_renderer,sprite_line_buffer,sprite_renderer}.v \
         vera/fpga/source/video/video_{vga,composite,modulator,modulator_coslut,modulator_sinlut}.v \
         vera/fpga/source/audio/{audio,audio_fifo,dacif,pcm,psg}.v \
         vera/fpga/source/spi/spictrl.v; do x16_sources+=("CORE/x16_mister/$f"); done
composer=vera/fpga/source/graphics/composer.v
x16_sources+=(CORE/rtl/x16_vera_top.v CORE/rtl/x16_bank_ram.sv CORE/rtl/x16_sdram.sv CORE/rtl/x16_rtc.sv CORE/rtl/x16_machine.sv)

die()  { echo "sim.sh: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "$1 not on PATH; run: source scripts/env.sh"; }

# quiet <log> <command...>: output goes to the log, shown only if the command fails
quiet() {
   local log="$1"; shift
   "$@" > "$log" 2>&1 || { grep -iE 'error' "$log" | head -20 >&2 || true; die "$1 failed, see ${log#"$root"/}"; }
}

# header <file> <key>: words of its `// <key>:` (VHDL: `-- <key>:`) lines, one per line
header() { sed -nE "s#^(//|--)[[:space:]]*$2:[[:space:]]*##p" "$1" | tr -s ' \t' '\n' | sed '/^$/d'; }

tb() {
   local name="${1:-}" sim=verilator
   [ -n "$name" ] || die "usage: scripts/sim.sh tb <name> [--xsim] [simulation arguments]"
   shift
   if [ "${1:-}" = --xsim ]; then sim=xsim; shift; fi
   local tbfile="$root/sim/tb/tb_$name.sv" run="$build/$name-$sim" dep x16=0 cpu=0 sources=() vhdl=() lang=sv
   [[ " $* " != *" +C02 "* ]] || run="$build/$name-c02-$sim"        # so that both CPUs can run at the same time
   if [ ! -f "$tbfile" ] && [ -f "${tbfile%.sv}.vhd" ]; then
      tbfile="${tbfile%.sv}.vhd"; lang=vhdl; sim=xsim; run="$build/$name-$sim"
   fi
   [ -f "$tbfile" ] || die "no testbench ${tbfile#"$root"/}"
   [ -f "$upstream/x16.sv" ] || die "submodule CORE/x16_mister is missing: git submodule update --init"

   while read -r dep; do
      if [ "$dep" = @cpu ]; then cpu=1; continue; fi
      if [ "$dep" = @x16 ]; then
         x16=1; cpu=1
         for dep in "${x16_sources[@]}"; do
            [ -f "$root/$dep" ] || die "missing file $dep"
            sources+=("$root/$dep")
         done
         continue
      fi
      [ -f "$root/$dep" ] || die "missing file $dep (sim-deps of ${tbfile#"$root"/})"
      case "$dep" in *.vhd) vhdl+=("$root/$dep") ;; *) sources+=("$root/$dep") ;; esac
   done < <(header "$tbfile" sim-deps)
   if [ "$lang" = vhdl ]; then vhdl+=("$tbfile"); else sources+=("$tbfile"); fi

   rm -rf "$run"; mkdir -p "$run"; cd "$run"

   # palette_ram.v reads its .mem file by a path relative to the run folder; without it the palette is black
   if [ "$x16" -eq 1 ]; then
      ln -s "$upstream/vera_source_original" vera_source_original
      # composer.v has a blocking assignment in a clocked block. In the FPGA it is a plain flip-flop; in simulation it
      # races with the palette read and can cost the last pixel column. Simulate a copy with `<=`.
      sed 's/display_active = hactive/display_active <= hactive/' "$upstream/$composer" > composer.v
      grep -q 'display_active <= hactive' composer.v || die "composer.v has changed: check the display_active fix"
      sources=("${sources[@]/#"$upstream/$composer"/"$run/composer.v"}")
   fi

   local prg program; mapfile -t program < <(header "$tbfile" sim-program)
   if [ "${#program[@]}" -gt 0 ]; then
      need ca65
      [ "${#program[@]}" -eq 3 ] || die "sim-program needs: <file>.s <file>.cfg <cpu>"
      prg="$(basename "${program[0]}" .s)"
      ca65 --cpu "${program[2]}" "$root/${program[0]}" -o "$prg.o"
      ld65 -C "$root/${program[1]}" "$prg.o" -o "$prg.out"
      od -An -v -tx1 -w1 "$prg.out" | tr -d ' ' > "$prg.hex"
   fi

   for dep in $(header "$tbfile" sim-cart); do
      [ "${#program[@]}" -gt 0 ] || die "sim-cart needs sim-program"
      python3 "$root/scripts/mk-cart.py" "$prg.out" "$dep"
   done

   local rom rom_file="${X16_ROM:-$root/rom.bin}"
   rom="$(header "$tbfile" sim-rom)"
   if [ -n "$rom" ]; then
      [ -f "$rom_file" ] || die "no X16 ROM at $rom_file; set X16_ROM"
      ln -s "$(realpath "$rom_file")" "$rom"
   fi

   local images; mapfile -t images < <(header "$tbfile" sim-sd)
   if [ "${#images[@]}" -gt 0 ]; then
      if [ ! -f "$build/sd.img" ] || [ "$root/scripts/mk-sd-image.sh" -nt "$build/sd.img" ] ||
         [ "$root/sim/programs/ramtest.s" -nt "$build/sd.img" ]; then bash "$root/scripts/mk-sd-image.sh"; fi
      for dep in "${images[@]}"; do ln -s "$build/$dep" "$dep"; done
   fi

   echo "== tb_$name: $sim"
   if [ "$sim" = xsim ]; then
      need xelab
      [ "$cpu" -eq 0 ] || quiet xvhdl.out xvhdl -2008 "${cpu_vhdl[@]}"
      if [ "$x16" -eq 1 ]; then
         quiet xvhdl-c02.out xvhdl -2008 -work mj65c02 "${c02_vhdl[@]}"
         quiet xvhdl-c02wrap.out xvhdl -2008 -L mj65c02 "$c02_wrap"
      fi
      [ "${#sources[@]}" -eq 0 ] || quiet xvlog.out xvlog -sv "${sources[@]}"
      [ "${#vhdl[@]}" -eq 0 ] || quiet xvhdl-tb.out xvhdl -2008 "${vhdl[@]}"
      # Xilinx's libraries are compiled in Vivado's installation; the xpm models refer to its glbl module
      local tops=("tb_$name")
      if [ "${#vhdl[@]}" -gt 0 ]; then
         quiet xvlog-glbl.out xvlog "${XILINX_VIVADO:?run: source scripts/env.sh}/data/verilog/src/glbl.v"
         tops+=(glbl)
      fi
      local libs=(); [ "$x16" -eq 0 ] || libs=(-L mj65c02)
      local options; mapfile -t options < <(header "$tbfile" sim-xelab)
      quiet xelab.out xelab "${options[@]}" -timescale 1ns/1ps -L work "${libs[@]}" -L unisim -L xpm "${tops[@]}" -s tb
      local args=() a
      for a in "$@"; do args+=(-testplusarg "${a#+}"); done
      # xsim exits with 0 even after $fatal: look for the message as well
      xsim tb -R "${args[@]}" | tee run.log
      ! grep -qE '^(Fatal|Error|ERROR|FATAL_ERROR|Failure)' run.log || die "tb_$name failed"
   else
      need verilator
      if [ "$cpu" -eq 1 ]; then
         need ghdl
         quiet ghdl-a.out ghdl -a --std=08 "${cpu_vhdl[@]}"
         # --latches: GHDL sees latches in the `case ... when others => null` of ALU.vhd, whose other
         # choices already cover every 0/1 value: they never hold a value.
         ghdl --synth --std=08 --latches --out=verilog p65c816_wrap > cpu.v 2> ghdl-synth.out \
            || die "ghdl --synth failed, see ${run#"$root"/}/ghdl-synth.out"
         sources=("$run/cpu.v" "${sources[@]}")
      fi
      local limits=()
      if [ "$x16" -eq 1 ]; then
         # -fsynopsys: std_logic_unsigned. Its microcode becomes one constant of 90,112 bits, more than Verilator allows by default
         quiet ghdl-a-c02.out ghdl -a --std=08 -fsynopsys --work=mj65c02 "${c02_vhdl[@]}"
         quiet ghdl-a-c02wrap.out ghdl -a --std=08 -fsynopsys -P. "$c02_wrap"
         ghdl --synth --std=08 -fsynopsys -P. --out=verilog mj65c02_wrap > cpu02.v 2> ghdl-synth-c02.out \
            || die "ghdl --synth of the 65C02 failed, see ${run#"$root"/}/ghdl-synth-c02.out"
         sources=("$run/cpu02.v" "${sources[@]}")
         limits=(--max-num-width 131072)
      fi
      if [ "${#vhdl[@]}" -gt 0 ]; then
         need ghdl
         local top tops; mapfile -t tops < <(header "$tbfile" sim-entities)
         [ "${#tops[@]}" -gt 0 ] || tops=("$(basename "${vhdl[-1]}" .vhd)")
         quiet ghdl-a-tb.out ghdl -a --std=08 "${vhdl[@]}"
         for top in "${tops[@]}"; do
            ghdl --synth --std=08 --out=verilog "$top" > "$top.v" 2> "ghdl-synth-$top.out" \
               || die "ghdl --synth $top failed, see ${run#"$root"/}/ghdl-synth-$top.out"
            sources=("$run/$top.v" "${sources[@]}")
         done
      fi
      # Lint is off: upstream's code is not ours to clean, and Vivado checks it at elaboration.
      quiet verilator.out verilator --binary --timing -j 4 -O3 -Wno-fatal -Wno-lint "${limits[@]}" --timescale 1ns/1ps \
         --top "tb_$name" --Mdir obj "${sources[@]}"
      local parts; parts="$(header "$tbfile" sim-parts)"
      if [ -z "$parts" ] || [[ " $* " == *" +PART="* ]]; then
         "./obj/Vtb_$name" "$@" | tee run.log
      else
         local i pids=() bad=0
         for ((i = 1; i <= parts; i++)); do "./obj/Vtb_$name" "+PART=$i" "$@" > "run-$i.log" 2>&1 & pids+=($!); done
         for ((i = 1; i <= parts; i++)); do
            wait "${pids[i-1]}" || { bad=1; echo "== part $i FAILED"; }
            sed "s/^/$i: /" "run-$i.log"
         done
         [ "$bad" -eq 0 ] || die "tb_$name failed"
      fi
   fi
   local folder f
   for dep in sd-out*.img; do
      [ -f "$dep" ] || continue
      folder=
      for f in "${dep%.img}"@*; do
         [ -f "$f" ] || continue
         folder="${dep%.img}.files"
         mkdir -p "$folder"; cp "$f" "$folder/${f#*@}"
      done
      bash "$root/scripts/check-sd-image.sh" "$dep" ${folder:+"$folder"}
   done
}

case "${1:-}" in
   tb)    shift; tb "$@" ;;
   sources) printf '%s\n' "${cpu_vhdl[@]#"$root"/}" "${c02_vhdl[@]#"$root"/}" "${c02_wrap#"$root"/}" "${x16_sources[@]}" ;;
   clean) rm -rf "$build"; echo "removed ${build#"$root"/}" ;;
   *)     sed -n '2,${/^#/!q;p}' "$0"; exit 2 ;;
esac
