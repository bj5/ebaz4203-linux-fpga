#!/usr/bin/env bash
# JTAG helper for native Digilent/Xilinx USB JTAG (or XVC if EBAZ_XVC_URL is set).
#   ./tools/jtag.sh scan                 scan the JTAG chain
#   ./tools/jtag.sh program [file.bit]   load a bitstream into the PL over JTAG (default dist/ebaz_base.bit)
#   ./tools/jtag.sh uboot [elf] [bit]    reset PS, fix SLCR clocks, load bitstream + U-Boot ELF into DDR3
#   ./tools/jtag.sh reset                issue a Zynq system reset and clear DBGVCR vector catch
#   ./tools/jtag.sh cleanup              clear DBGVCR vector catch and resume caught cores
#   ./tools/jtag.sh ila [mrx|mtx|node]   capture and decode an ILA trace (needs --ila build)
#   ./tools/jtag.sh stop                 stop any running hw_server / legacy xvcd.py

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

CMD="${1:-scan}"
ARG2="${2:-}"
ARG3="${3:-}"
WORK="$EBAZ_CACHE/jtag"
mkdir -p "$WORK"

stop_hw_server() {
    pkill -u "$(id -u)" -x hw_server 2>/dev/null || true
    pkill -u "$(id -u)" -f 'tools/xvcd\.py' 2>/dev/null || true
}

if [[ "$CMD" == "stop" ]]; then
    stop_hw_server
    echo "stopped"
    exit 0
fi

VIVADO_BIN="$(find_vivado_bin || true)"
if [[ -z "$VIVADO_BIN" ]]; then
    echo "ERROR: Vivado not found (set VIVADO_BIN or XILINX_VIVADO)" >&2
    exit 1
fi
PY="$(find_python || true)"
if [[ -z "$PY" ]]; then
    echo "ERROR: python3 not found" >&2
    exit 1
fi

start_hw_server() {
    stop_hw_server
    sleep 0.2
    "$VIVADO_BIN/hw_server" -s tcp::3121 >"$WORK/hw_server.log" 2>&1 &
    local ready=0
    local i
    for i in $(seq 1 50); do
        if "$PY" -c "import socket; s=socket.create_connection(('127.0.0.1', 3121), 0.3); s.close()" 2>/dev/null; then
            ready=1
            break
        fi
        sleep 0.3
    done
    if [[ "$ready" -ne 1 ]]; then
        echo "ERROR: hw_server did not start on localhost:3121" >&2
        cat "$WORK/hw_server.log" >&2 || true
        stop_hw_server
        exit 1
    fi
}

trap stop_hw_server EXIT

case "$CMD" in
    reset)
        stop_hw_server
        set +e
        out="$("$VIVADO_BIN/xsdb" "$SCRIPT_DIR/jtag_cleanup.tcl" reset 2>&1)"
        rc=$?
        set -e
        stop_hw_server
        if [[ "$rc" -eq 0 && "$out" == *"system reset issued"* ]]; then
            printf '%s\n' "$out" | grep -E '^XSDB' || true
            echo "JTAG reset done"
            exit 0
        fi
        printf '%s\n' "$out" | tail -n 10
        echo "JTAG reset FAILED" >&2
        exit 1
        ;;
    uboot)
        ELF="${ARG2:-$REPO_ROOT/dist/u-boot}"
        BIT="${ARG3:-$REPO_ROOT/dist/ebaz_base.bit}"
        if [[ ! -f "$ELF" ]]; then
            echo "ERROR: missing U-Boot ELF $ELF (run ./dev.sh uboot)" >&2
            exit 1
        fi
        stop_hw_server
        set +e
        if [[ -f "$BIT" ]]; then
            out="$("$VIVADO_BIN/xsdb" "$SCRIPT_DIR/jtag_uboot.tcl" "$ELF" "$BIT" 2>&1)"
        else
            out="$("$VIVADO_BIN/xsdb" "$SCRIPT_DIR/jtag_uboot.tcl" "$ELF" 2>&1)"
        fi
        rc=$?
        set -e
        stop_hw_server
        if [[ "$rc" -eq 0 && "$out" == *"u-boot started"* ]]; then
            printf '%s\n' "$out" | grep -E '^XSDB' || true
            echo "JTAG uboot done"
            exit 0
        fi
        printf '%s\n' "$out" | tail -n 15
        echo "JTAG uboot FAILED" >&2
        exit 1
        ;;
    cleanup)
        stop_hw_server
        "$VIVADO_BIN/xsdb" "$SCRIPT_DIR/jtag_cleanup.tcl"
        stop_hw_server
        ;;
    ila)
        DIR="${ARG2:-mrx}"
        LTX="$REPO_ROOT/dist/ebaz_base.ltx"
        if [[ ! -f "$LTX" ]]; then
            echo "ERROR: missing $LTX (build with ./dev.sh build --ila and program that bitstream)" >&2
            exit 1
        fi
        cp -f "$LTX" "$WORK/probes.ltx"
        rm -f "$WORK/ila.csv"
        start_hw_server
        set +e
        (
            cd "$WORK"
            "$VIVADO_BIN/vivado" -mode batch -nojournal -log "$WORK/ila.log" \
                -source "$SCRIPT_DIR/ila.tcl" -tclargs "$WORK/probes.ltx" "$WORK/ila.csv" "$DIR"
        ) | grep -E '^(ILA|ERROR)'
        rc="${PIPESTATUS[0]}"
        set -e
        stop_hw_server
        if [[ -f "$WORK/ila.csv" ]]; then
            mkdir -p "$REPO_ROOT/dist"
            cp -f "$WORK/ila.csv" "$REPO_ROOT/dist/ila.csv"
            "$PY" "$SCRIPT_DIR/ila_decode.py" "$WORK/ila.csv" "$DIR"
        fi
        exit "$rc"
        ;;
    program)
        BIT="${ARG2:-$REPO_ROOT/dist/ebaz_base.bit}"
        if [[ ! -f "$BIT" ]]; then
            echo "ERROR: missing bitstream $BIT" >&2
            exit 1
        fi
        BIT_ABS="$(cd "$(dirname "$BIT")" && pwd)/$(basename "$BIT")"
        STAGE="$WORK/stage"
        rm -rf "$STAGE"
        mkdir -p "$STAGE"
        cp -f "$BIT_ABS" "$STAGE/design.bit"
        TCLARGS=(program "$STAGE/design.bit")
        LTX_SRC="${BIT_ABS%.*}.ltx"
        if [[ -f "$LTX_SRC" ]]; then
            cp -f "$LTX_SRC" "$STAGE/design.ltx"
            TCLARGS+=("$STAGE/design.ltx")
        fi
        # Quiet any users touching PL registers on the board's Linux before reloading the fabric.
        "$PY" - "$EBAZ_BOARD_IP" <<'PYEOF' || true
import socket, sys, time
ip = sys.argv[1]
try:
    with socket.create_connection((ip, 23), 1.5) as s:
        time.sleep(0.5)
        s.sendall(b"killall webdash ditherpwm pkt 2>/dev/null\n")
        time.sleep(0.5)
        print("stopped PL users on the board (webdash)")
except OSError:
    pass
PYEOF
        start_hw_server
        set +e
        (
            cd "$WORK"
            "$VIVADO_BIN/vivado" -mode batch -nojournal -log "$WORK/jtag.log" \
                -source "$SCRIPT_DIR/jtag.tcl" -tclargs "${TCLARGS[@]}"
        ) | grep -E '^(JTAG|ERROR)'
        rc="${PIPESTATUS[0]}"
        set -e
        stop_hw_server
        exit "$rc"
        ;;
    scan)
        start_hw_server
        set +e
        (
            cd "$WORK"
            "$VIVADO_BIN/vivado" -mode batch -nojournal -log "$WORK/jtag.log" \
                -source "$SCRIPT_DIR/jtag.tcl" -tclargs scan
        ) | grep -E '^(JTAG|ERROR)'
        rc="${PIPESTATUS[0]}"
        set -e
        stop_hw_server
        exit "$rc"
        ;;
    *)
        echo "Usage: $0 {scan|program [file.bit]|uboot [elf] [bit]|reset|cleanup|ila [mrx|mtx|node]|stop}" >&2
        exit 1
        ;;
esac
