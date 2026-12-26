#!/usr/bin/env bash
# Package FSBL + FPGA bitstream + U-Boot ELF into dist/BOOT.BIN using AMD bootgen.
#   ./tools/build_bootbin.sh          -> dist/BOOT.BIN

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

VIVADO_BIN="$(find_vivado_bin || true)"
if [[ -z "$VIVADO_BIN" || ! -x "$VIVADO_BIN/bootgen" ]]; then
    echo "ERROR: bootgen not found in Vivado bin (${VIVADO_BIN:-missing})" >&2
    exit 1
fi

FSBL="${EBAZ_FSBL:-/opt/hdd/my/ebaz4203/ebaz4203-cleanup/ARM_FPGA_bin/fsbl.elf}"
BIT="$REPO_ROOT/dist/ebaz_base.bit"
UBOOT="$REPO_ROOT/dist/u-boot"
OUT="$REPO_ROOT/dist/BOOT.BIN"

for f in "$FSBL" "$BIT" "$UBOOT"; do
    if [[ ! -f "$f" ]]; then
        echo "ERROR: missing required file: $f" >&2
        exit 1
    fi
done

STAGE="$EBAZ_CACHE/bootbin"
mkdir -p "$STAGE"
# bootgen identifies ELF partitions by the .elf extension.
cp -f "$UBOOT" "$STAGE/u-boot.elf"

BIF="$STAGE/boot.bif"
cat >"$BIF" <<BIFEOF
the_ROM_image:
{
    [bootloader]$(readlink -f "$FSBL")
    $(readlink -f "$BIT")
    $(readlink -f "$STAGE/u-boot.elf")
}
BIFEOF

"$VIVADO_BIN/bootgen" -arch zynq -image "$BIF" -o "$OUT" -w on

SZ="$(stat -c %s "$OUT")"
MAX_SZ=$((4 * 1024 * 1024))
if (( SZ > MAX_SZ )); then
    echo "ERROR: $OUT ($SZ bytes) exceeds 4 MiB boot partition ($MAX_SZ bytes)" >&2
    exit 1
fi
echo "Built: $OUT ($SZ bytes)"
