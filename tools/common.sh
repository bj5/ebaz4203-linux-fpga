#!/usr/bin/env bash
# Shared Linux environment helpers for EBAZ4203 development scripts.

COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$COMMON_DIR/.." && pwd)"
EBAZ_CACHE="${EBAZ_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/EBAZ4203}"
EBAZ_BUILD_DIR="${EBAZ_BUILD_DIR:-$REPO_ROOT/build}"
find_host_ip() {
    if [[ -n "${EBAZ_HOST_IP:-}" ]]; then
        printf '%s\n' "$EBAZ_HOST_IP"
        return 0
    fi
    local ip=""
    if command -v ip >/dev/null 2>&1; then
        ip="$(ip -o -4 addr show | awk '/inet 192\.168\.2\./ {sub(/\/.*/, "", $4); print $4; exit}' || true)"
    fi
    printf '%s\n' "${ip:-192.168.2.239}"
}

EBAZ_HOST_IP="$(find_host_ip)"
EBAZ_BOARD_IP="${EBAZ_BOARD_IP:-192.168.2.20}"
EBAZ_NODE_IP="${EBAZ_NODE_IP:-${EBAZ_NODE:-192.168.2.21}}"
EBAZ_NODE="${EBAZ_NODE:-$EBAZ_NODE_IP}"

export EBAZ_CACHE EBAZ_BUILD_DIR EBAZ_HOST_IP EBAZ_BOARD_IP EBAZ_NODE_IP EBAZ_NODE

find_vivado_bin() {
    local d
    if [[ -n "${VIVADO_BIN:-}" && -x "${VIVADO_BIN}/vivado" ]]; then
        printf '%s\n' "$VIVADO_BIN"
        return 0
    fi
    if [[ -n "${XILINX_VIVADO:-}" && -x "${XILINX_VIVADO}/bin/vivado" ]]; then
        printf '%s\n' "${XILINX_VIVADO}/bin"
        return 0
    fi
    if command -v vivado >/dev/null 2>&1; then
        dirname "$(command -v vivado)"
        return 0
    fi
    for d in \
        /opt/hdd/my/AMD/2025.2/Vivado/bin \
        /opt/AMD/*/Vivado/bin \
        /tools/Xilinx/Vivado/*/bin \
        /opt/Xilinx/Vivado/*/bin; do
        if [[ -x "$d/vivado" ]]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

find_arm_cross_compile() {
    local c
    if [[ -n "${CROSS_COMPILE:-}" && -x "${CROSS_COMPILE}gcc" ]]; then
        printf '%s\n' "$CROSS_COMPILE"
        return 0
    fi
    if command -v arm-linux-gnueabihf-gcc >/dev/null 2>&1; then
        printf '%s\n' "arm-linux-gnueabihf-"
        return 0
    fi
    for c in \
        /opt/hdd/my/AMD/2025.2/gnu/aarch32/lin/gcc-arm-linux-gnueabi/bin/arm-linux-gnueabihf-gcc \
        /opt/AMD/*/gnu/aarch32/lin/gcc-arm-linux-gnueabi/bin/arm-linux-gnueabihf-gcc \
        /tools/Xilinx/Vitis/*/gnu/aarch32/lin/gcc-arm-linux-gnueabi/bin/arm-linux-gnueabihf-gcc; do
        if [[ -x "$c" ]]; then
            printf '%s\n' "${c%gcc}"
            return 0
        fi
    done
    return 1
}

find_python() {
    if [[ -x "$REPO_ROOT/.venv/bin/python" ]]; then
        printf '%s\n' "$REPO_ROOT/.venv/bin/python"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    return 1
}

find_serial_port() {
    if [[ -n "${EBAZ_PORT:-}" ]]; then
        printf '%s\n' "$EBAZ_PORT"
        return 0
    fi

    local p base lower
    local -a by_id_candidates=()
    local -a preferred=()
    local -a other=()

    shopt -s nullglob
    by_id_candidates=(/dev/serial/by-id/*)
    shopt -u nullglob

    for p in "${by_id_candidates[@]}"; do
        base="$(basename "$p")"
        lower="${base,,}"
        # Skip JTAG cables (e.g. Digilent FT232H enumerates as ttyUSB0).
        if [[ "$lower" == *digilent* || "$lower" == *xilinx* || "$lower" == *jtag* ]]; then
            continue
        fi
        if [[ "$lower" == *cp210* || "$lower" == *silicon_labs* || "$lower" == *ch340* || "$lower" == *1a86* || "$lower" == *pl2303* || "$lower" == *ft232r* ]]; then
            preferred+=("$p")
        else
            other+=("$p")
        fi
    done

    if (( ${#preferred[@]} > 0 )); then
        printf '%s\n' "${preferred[0]}"
        return 0
    fi
    if (( ${#other[@]} > 0 )); then
        printf '%s\n' "${other[0]}"
        return 0
    fi

    local -a dev_candidates=()
    shopt -s nullglob
    dev_candidates=(/dev/ttyUSB* /dev/ttyACM*)
    shopt -u nullglob
    for p in "${dev_candidates[@]}"; do
        printf '%s\n' "$p"
        return 0
    done
    return 1
}

find_arm_cross_compile() {
    local c
    if [[ -n "${CROSS_COMPILE:-}" && -x "${CROSS_COMPILE}gcc" ]]; then
        printf '%s\n' "$CROSS_COMPILE"
        return 0
    fi
    if command -v arm-linux-gnueabihf-gcc >/dev/null 2>&1; then
        printf '%s\n' "arm-linux-gnueabihf-"
        return 0
    fi
    for c in \
        /opt/hdd/my/AMD/2025.2/gnu/aarch32/lin/gcc-arm-linux-gnueabi/bin/arm-linux-gnueabihf-gcc \
        /opt/AMD/*/gnu/aarch32/lin/gcc-arm-linux-gnueabi/bin/arm-linux-gnueabihf-gcc \
        /tools/Xilinx/Vitis/*/gnu/aarch32/lin/gcc-arm-linux-gnueabi/bin/arm-linux-gnueabihf-gcc; do
        if [[ -x "$c" ]]; then
            printf '%s\n' "${c%gcc}"
            return 0
        fi
    done
    return 1
}
