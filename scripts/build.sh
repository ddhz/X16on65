#!/usr/bin/env bash
# Build a MEGA65 bitstream in Vivado batch mode.
# Usage: scripts/build.sh [R6|R5] [implementation strategy]   (default R6, project's strategy)
# Output: CORE/CORE-<rev>.runs/impl_1/mega65_<rev>.bit, reports next to it (timing_summary,
# clock_interaction, utilization, utilization_hier, clocks, bus_skew).
# Prerequisites: `source scripts/env.sh`, QNICE toolchain built (see docs/building.md).
set -euo pipefail
rev="${1:-R6}"
case "$rev" in R5|R6) ;; *) echo "build.sh: board $rev: only R6 and R5" >&2; exit 1;; esac
root="$(cd "$(dirname "$0")/.." && pwd)"
# No-op xclip shim: the QNICE asm script (run by Vivado's pre-synthesis hook) copies its output
# to the clipboard and fails without an X display.
export PATH="$root/scripts/shims:$PATH"
X16_BOARD="$rev" python3 "$root/scripts/check-menu.py"
cd "$root/CORE"
# What this build is made of, for scripts/make-release.py: commit, number of uncommitted changes, time
{
   git rev-parse HEAD || echo none
   { git status --porcelain --untracked-files=no "$root"; git ls-files -o --exclude-standard "$root/CORE" "$root/M2M"; } | wc -l
   date +%s
} > "vivado-source-$rev.log"
exec vivado -mode batch -nojournal -log "vivado-build-$rev.log" \
     -source "$root/scripts/build.tcl" -tclargs "$rev" "${2:-}"
