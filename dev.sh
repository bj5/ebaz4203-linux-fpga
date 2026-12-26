#!/usr/bin/env bash
# EBAZ4203 Linux development front door.
#
#   ./dev.sh doctor                 check tools, JTAG, USB-TTY, network and permissions
#   ./dev.sh sim                    simulate the PL block (self-checking)
#   ./dev.sh build [--ila]          build the bitstream (refuses one that misses timing)
#   ./dev.sh uboot                  cross-compile mainline U-Boot ELF (for JTAG RAM boot)
#   ./dev.sh kernel                 cross-compile mainline Linux 6.6 LTS kernel + DTB
#   ./dev.sh apps                   compile board programs and boot images (kernel, dtb, initramfs)
#   ./dev.sh bootbin                package FSBL + bitstream + U-Boot into dist/BOOT.BIN
#   ./dev.sh flash [--no-backup]    flash BOOT.BIN + kernel + DTB + initramfs to NAND (CRC-verified)
#   ./dev.sh boot [args]            load bitstream + our Linux into the board's RAM
#   ./dev.sh test                   hardware regression test (~2 min, needs our Linux running)
#   ./dev.sh all [--ila]            sim, build, apps, boot, test
#   ./dev.sh sh "cmd" ["cmd"...]    run commands on the board's Linux
#   ./dev.sh run <app> [args]       compile apps/<app>.c, send it to the board, run it
#   ./dev.sh jtag scan|program|uboot|reset|cleanup|ila [mrx|mtx|node]|stop
#   ./dev.sh console                open interactive 115200 serial console on USB-TTY
#   ./dev.sh stream [args]          watch the telemetry stream the FPGA sends (tools/fpgastream.py)
#   ./dev.sh regs id|read|write|watch|rtt ...   FPGA registers over UDP, without the CPU
#   ./dev.sh backup [args]          read-only copy of the board's NAND into backup/
#
# Docs: README.md, docs/workflow.md. Nothing here writes the board's flash.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tools/common.sh
source "$SCRIPT_DIR/tools/common.sh"

PY="$(find_python || true)"
if [[ -z "$PY" ]]; then
    echo "ERROR: python3 not found" >&2
    exit 1
fi

do_doctor() {
    local fail=0
    say() {
        local ok="$1" what="$2" hint="${3:-}" optional="${4:-0}" tag
        if [[ "$ok" -eq 1 ]]; then
            tag="ok  "
        elif [[ "$optional" -eq 1 ]]; then
            tag="warn"
        else
            tag="MISS"
            fail=$((fail + 1))
        fi
        if [[ "$ok" -eq 1 ]]; then
            printf '%s  %-48s\n' "$tag" "$what"
        else
            printf '%s  %-48s %s\n' "$tag" "$what" "$hint"
        fi
    }

    local viv_bin=""
    viv_bin="$(find_vivado_bin || true)"
    say "$([[ -n "$viv_bin" && -x "$viv_bin/vivado" ]] && echo 1 || echo 0)" \
        "Vivado (${viv_bin:-not found})" \
        "set VIVADO_BIN or XILINX_VIVADO to your Vivado install"
    say "$([[ -n "$viv_bin" && -x "$viv_bin/xsdb" ]] && echo 1 || echo 0)" \
        "xsdb (JTAG reset / cleanup)" \
        "part of Vivado"
    say "$([[ -n "$viv_bin" && -x "$viv_bin/hw_server" ]] && echo 1 || echo 0)" \
        "hw_server (JTAG server)" \
        "part of Vivado"

    local pyv=""
    pyv="$("$PY" --version 2>&1 || true)"
    say "$([[ "$pyv" == *"Python 3"* ]] && echo 1 || echo 0)" \
        "python ($PY: $pyv)" \
        "install Python 3"

    local m
    for m in serial fdt; do
        if "$PY" -c "import $m" >/dev/null 2>&1; then
            say 1 "python module $m"
        else
            say 0 "python module $m" "$PY -m pip install -r tools/requirements.txt"
        fi
    done

    local zig_ok=0
    if [[ -n "${EBAZ_ZIG:-}" && -x "${EBAZ_ZIG}" ]]; then
        zig_ok=1
    elif [[ -d "$EBAZ_CACHE/toolchain/zig" ]]; then
        zig_ok=1
    fi
    say "$zig_ok" "Zig (ARM C compiler for board programs)" \
        "downloads itself on the first ./dev.sh apps" 1

    local port=""
    port="$(find_serial_port || true)"
    if [[ -n "$port" && -e "$port" ]]; then
        local port_disp="$port"
        if [[ -L "$port" ]]; then
            port_disp="$(basename "$port") -> $(readlink -f "$port")"
        fi
        if [[ -r "$port" && -w "$port" ]]; then
            say 1 "USB-TTY console ($port_disp)"
        else
            say 0 "USB-TTY console ($port_disp)" \
                "no rw permission: sudo usermod -aG dialout \$USER (re-login) or check udev"
        fi
    else
        say 0 "USB-TTY console (non-JTAG ttyUSB/ttyACM)" \
            "plug in USB-UART or set EBAZ_PORT=/dev/ttyUSBX"
    fi

    if command -v lsusb >/dev/null 2>&1; then
        local jtag_line=""
        jtag_line="$(lsusb | grep -E '0403:6014|0403:6010|0403:6011|03fd:' | head -n 1 || true)"
        if [[ -n "$jtag_line" ]]; then
            local bus dev devnode
            read -r _ bus _ dev _ <<<"$jtag_line"
            dev="${dev%:}"
            devnode="/dev/bus/usb/${bus}/${dev}"
            if [[ -e "$devnode" && ( -r "$devnode" && -w "$devnode" ) ]]; then
                say 1 "USB JTAG (${jtag_line#*: ID })"
            else
                say 0 "USB JTAG (${jtag_line#*: ID })" \
                    "no rw permission on $devnode: check plugdev group / udev rules"
            fi
        else
            say 0 "USB JTAG (Digilent/Xilinx)" \
                "connect Digilent/Xilinx JTAG cable (or set EBAZ_XVC_URL for XVC)" 1
        fi
    else
        say 0 "lsusb" "install usbutils to check USB JTAG presence" 1
    fi

    local ip_ok=0
    local ip_hint="sudo ip addr add ${EBAZ_HOST_IP}/24 dev <board-iface>  (or set EBAZ_HOST_IP)"
    if command -v ip >/dev/null 2>&1; then
        if ip -o -4 addr show | grep -qE "inet ${EBAZ_HOST_IP//./\\.}/"; then
            ip_ok=1
        fi
    fi
    say "$ip_ok" "host IP ${EBAZ_HOST_IP} on board link" "$ip_hint"

    local p69_ok=0
    local unpriv_port=""
    if [[ "$EUID" -eq 0 ]]; then
        p69_ok=1
    elif [[ -r /proc/sys/net/ipv4/ip_unprivileged_port_start ]]; then
        unpriv_port="$(cat /proc/sys/net/ipv4/ip_unprivileged_port_start)"
        if [[ "$unpriv_port" -le 69 ]]; then
            p69_ok=1
        fi
    fi
    if [[ "$p69_ok" -eq 0 ]] && command -v getcap >/dev/null 2>&1; then
        local py_real
        py_real="$(readlink -f "$PY")"
        if getcap "$py_real" 2>/dev/null | grep -q 'cap_net_bind_service'; then
            p69_ok=1
        fi
    fi
    say "$p69_ok" "TFTP UDP port 69 bind capability" \
        "sudo sysctl -w net.ipv4.ip_unprivileged_port_start=69  (currently ${unpriv_port:-unknown})"

    local ksrc_ok=0
    if [[ -d "$REPO_ROOT/backup" || -f "$EBAZ_BUILD_DIR/kernel-out/uImage" ]]; then
        ksrc_ok=1
    fi
    say "$ksrc_ok" "Linux kernel source (backup/ or build/)" \
        "./dev.sh kernel  (or ./dev.sh backup for stock NAND)" 1
    say "$([[ -f "$REPO_ROOT/dist/u-boot" ]] && echo 1 || echo 0)" \
        "U-Boot ELF (dist/u-boot)" \
        "./dev.sh uboot  (for JTAG RAM boot)" 1

    if ping -c 1 -W 1 "$EBAZ_BOARD_IP" >/dev/null 2>&1; then
        say 1 "board running our Linux ($EBAZ_BOARD_IP)"
    else
        say 0 "board running our Linux ($EBAZ_BOARD_IP)" "./dev.sh boot" 1
    fi

    if [[ "$fail" -gt 0 ]]; then
        printf '\n%d required item(s) missing\n' "$fail"
        exit 1
    fi
    printf '\nready\n'
}

do_console() {
    local port=""
    port="$(find_serial_port || true)"
    if [[ -z "$port" ]]; then
        echo "ERROR: no serial console found (set EBAZ_PORT=/dev/ttyUSBX)" >&2
        exit 1
    fi
    echo "Opening $port at 115200 8N1 (Ctrl-] to exit with miniterm, Ctrl-a k with screen)"
    if "$PY" -c "import serial.tools.miniterm" >/dev/null 2>&1; then
        exec "$PY" -m serial.tools.miniterm "$port" 115200
    elif command -v screen >/dev/null 2>&1; then
        exec screen "$port" 115200
    else
        echo "ERROR: install pyserial or screen" >&2
        exit 1
    fi
}

TASK="${1:-help}"
if [[ $# -gt 0 ]]; then
    shift
fi

case "$TASK" in
    doctor)  do_doctor ;;
    sim)     exec "$REPO_ROOT/platform/sim/run_sim.sh" "$@" ;;
    build)   exec "$REPO_ROOT/tools/build.sh" "$@" ;;
    uboot)   exec "$REPO_ROOT/tools/build_uboot.sh" "$@" ;;
    kernel)  exec "$REPO_ROOT/tools/build_kernel.sh" "$@" ;;
    apps)    exec "$PY" "$REPO_ROOT/linux/make_boot.py" "$@" ;;
    bootbin) exec "$REPO_ROOT/tools/build_bootbin.sh" "$@" ;;
    flash)
        "$REPO_ROOT/tools/build_bootbin.sh"
        exec "$PY" "$REPO_ROOT/tools/flash_nand.py" "$@"
        ;;
    boot)    exec "$PY" "$SCRIPT_DIR/tools/ebaz.py" boot "$@" ;;
    test)    exec "$PY" "$SCRIPT_DIR/tools/regress.py" "$@" ;;
    all)
        "$SCRIPT_DIR/dev.sh" sim
        "$SCRIPT_DIR/dev.sh" build "$@"
        "$SCRIPT_DIR/dev.sh" apps
        "$SCRIPT_DIR/dev.sh" boot
        "$SCRIPT_DIR/dev.sh" test
        ;;
    sh)      exec "$PY" "$SCRIPT_DIR/tools/ebaz.py" sh "$@" ;;
    run)     exec "$PY" "$SCRIPT_DIR/tools/ebaz.py" run "$@" ;;
    jtag)    exec "$SCRIPT_DIR/tools/jtag.sh" "$@" ;;
    console) do_console ;;
    stream)  exec "$PY" "$SCRIPT_DIR/tools/fpgastream.py" "$@" ;;
    regs)    exec "$PY" "$SCRIPT_DIR/tools/fpgaregs.py" "$@" ;;
    backup)  exec "$PY" "$SCRIPT_DIR/tools/ebaz.py" backup "$@" ;;
    *)
        sed -n '2,18p' "$SCRIPT_DIR/dev.sh" | sed 's/^# \?//'
        ;;
esac
