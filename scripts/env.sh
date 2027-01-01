# Source this file (do not execute it): `source scripts/env.sh`
# Puts the project's pinned tools on PATH for the current shell only.
#
# Each tool is expected in $X16_TOOLS/<tool>/<version>/, by default in the folder tools of your home folder.
# The pinned versions below must match VERSIONS.md. Override a path with the variable if needed.

: "${X16_TOOLS:=$HOME/tools}"
: "${VIVADO_DIR:=$X16_TOOLS/Xilinx/Vivado/2022.2}"
: "${MEGA65_TOOLS_DIR:=$X16_TOOLS/mega65-tools/44c63d2}"
: "${OSS_CAD_SUITE_DIR:=$X16_TOOLS/oss-cad-suite/2026-12-15}"
: "${CC65_DIR:=$X16_TOOLS/cc65/568b49d}"

if [ -f "$VIVADO_DIR/settings64.sh" ]; then
   source "$VIVADO_DIR/settings64.sh"
else
   echo "env.sh: Vivado not found in $VIVADO_DIR (see docs/building.md)" >&2
fi

for _d in "$MEGA65_TOOLS_DIR/bin" "$OSS_CAD_SUITE_DIR/bin" "$CC65_DIR/bin"; do
   if [ -d "$_d" ]; then
      PATH="$_d:$PATH"
   else
      echo "env.sh: missing $_d (see docs/building.md)" >&2
   fi
done
export PATH
unset _d
