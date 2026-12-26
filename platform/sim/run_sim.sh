#!/usr/bin/env bash
# Run the ebaz_pl self-checking simulation with Vivado xsim on Linux.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../tools/common.sh
source "$HERE/../../tools/common.sh"

VIVADO_BIN="$(find_vivado_bin || true)"
if [[ -z "$VIVADO_BIN" ]]; then
    echo "ERROR: Vivado not found (set VIVADO_BIN or XILINX_VIVADO)" >&2
    exit 1
fi

WORK="$EBAZ_CACHE/sim"
rm -rf "$WORK"
mkdir -p "$WORK"

GLBL="$(dirname "$VIVADO_BIN")/data/verilog/src/glbl.v"
if [[ ! -f "$GLBL" ]]; then
    echo "ERROR: missing $GLBL" >&2
    exit 1
fi

cd "$WORK"
"$VIVADO_BIN/xvlog" "$REPO_ROOT"/platform/rtl/*.v "$HERE/tb_ebaz_pl.v" "$GLBL"
"$VIVADO_BIN/xelab" -debug off --timescale 1ns/1ps -L unisims_ver -s tb_sim work.tb_ebaz_pl work.glbl

set +e
sim_out="$("$VIVADO_BIN/xsim" tb_sim -runall 2>&1)"
rc=$?
set -e

filtered="$(printf '%s\n' "$sim_out" | grep -E '^(ok|FAIL|ALL|[0-9]+ TEST|     |DBG|MON|ERROR|FATAL|Fatal)' || true)"
if [[ -n "$filtered" ]]; then
    printf '%s\n' "$filtered"
else
    printf '%s\n' "$sim_out" | tail -n 30
fi

if [[ "$rc" -ne 0 ]] || printf '%s\n' "$filtered" | grep -qE '^(FAIL|ERROR|FATAL|Fatal)'; then
    echo "ERROR: simulation failed (see $WORK/xsim.log)" >&2
    exit 1
fi
