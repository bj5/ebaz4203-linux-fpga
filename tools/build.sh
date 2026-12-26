#!/usr/bin/env bash
# Build the platform bitstream on Linux.
#   ./tools/build.sh          -> dist/ebaz_base.bit (+ .bin)
#   ./tools/build.sh --ila    -> include Vivado ILA probes (.ltx)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

ILA_MODE="noila"
for arg in "$@"; do
    case "$arg" in
        --ila|-Ila) ILA_MODE="ila" ;;
        *)
            echo "Unknown option: $arg (expected --ila)" >&2
            exit 1
            ;;
    esac
done

VIVADO_BIN="$(find_vivado_bin || true)"
if [[ -z "$VIVADO_BIN" ]]; then
    echo "ERROR: Vivado not found (set VIVADO_BIN or XILINX_VIVADO)" >&2
    exit 1
fi

STAGE="$EBAZ_CACHE/platform-build"
DIST="$REPO_ROOT/dist"

rm -rf "$STAGE"
mkdir -p "$STAGE/work" "$STAGE/out" "$DIST"

set +e
(
    cd "$STAGE/work"
    "$VIVADO_BIN/vivado" -mode batch \
        -source "$REPO_ROOT/platform/build.tcl" \
        -tclargs "$STAGE/out" "$ILA_MODE" \
        -log "$STAGE/vivado.log" \
        -journal "$STAGE/vivado.jou" \
        -notrace
)
rc=$?
set -e

cp -f "$STAGE/vivado.log" "$DIST/vivado.log" 2>/dev/null || true

if [[ "$rc" -ne 0 || ! -f "$STAGE/out/ebaz_base.bit" ]]; then
    echo "ERROR: Vivado build failed; see $STAGE/vivado.log" >&2
    exit 1
fi

if [[ "$ILA_MODE" != "ila" ]]; then
    rm -f "$DIST/ebaz_base.ltx"
fi
cp -f "$STAGE/out/"* "$DIST/"
echo "Built: $DIST/ebaz_base.bit"
