#!/usr/bin/env bash
# Cross-compile mainline Linux 6.6.166 LTS kernel + DTB for EBAZ4203.
# Output: build/kernel-out/{uImage,zImage,ebaz.dtb,ebaz.dts} and dist/{uImage,ebaz.dtb,ebaz.dts}.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

VIVADO_BIN="$(find_vivado_bin || true)"
if [[ -n "$VIVADO_BIN" ]]; then
    export PATH="$VIVADO_BIN:$PATH"
fi

CROSS="$(find_arm_cross_compile || true)"
if [[ -z "$CROSS" ]]; then
    echo "ERROR: ARM cross-compiler (arm-linux-gnueabihf-gcc) not found" >&2
    exit 1
fi

PY="$(find_python || true)"
if [[ -z "$PY" ]]; then
    echo "ERROR: python3 not found" >&2
    exit 1
fi

KVER="6.6.166"
KTAR="$EBAZ_BUILD_DIR/cache/linux-${KVER}.tar.xz"
KURL="https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-${KVER}.tar.xz"
KSRC="$EBAZ_BUILD_DIR/linux-${KVER}"
KOUT="$EBAZ_BUILD_DIR/linux-build"
KRES="$EBAZ_BUILD_DIR/kernel-out"
DIST="$REPO_ROOT/dist"

mkdir -p "$EBAZ_BUILD_DIR/cache" "$KOUT" "$KRES" "$DIST"

if [[ ! -f "$KTAR" ]]; then
    curl -fL -o "$KTAR" "$KURL"
fi
if [[ ! -d "$KSRC" ]]; then
    tar -xf "$KTAR" -C "$EBAZ_BUILD_DIR"
fi

cp -f "$REPO_ROOT/linux/ebaz4203.dts" "$KSRC/arch/arm/boot/dts/xilinx/zynq-ebaz4203.dts"
if ! grep -q 'zynq-ebaz4203.dtb' "$KSRC/arch/arm/boot/dts/xilinx/Makefile"; then
    sed -i 's/zynq-ebaz4205\.dtb \\/zynq-ebaz4205.dtb \\\n\tzynq-ebaz4203.dtb \\/' "$KSRC/arch/arm/boot/dts/xilinx/Makefile"
fi

export ARCH=arm
export CROSS_COMPILE="$CROSS"

make -C "$KSRC" O="$KOUT" multi_v7_defconfig
"$KSRC/scripts/kconfig/merge_config.sh" -m -O "$KOUT" "$KOUT/.config" "$REPO_ROOT/linux/ebaz4203_kernel.fragment"
make -C "$KSRC" O="$KOUT" olddefconfig

# Verify DEVMEM constraints required by ebazctl / webdash / pkt / node.
grep -q '^CONFIG_DEVMEM=y$' "$KOUT/.config"
if grep -q '^CONFIG_STRICT_DEVMEM=y$' "$KOUT/.config" || grep -q '^CONFIG_IO_STRICT_DEVMEM=y$' "$KOUT/.config"; then
    echo "ERROR: STRICT_DEVMEM or IO_STRICT_DEVMEM is unexpectedly enabled" >&2
    exit 1
fi

make -C "$KSRC" O="$KOUT" -j"$(nproc)" zImage xilinx/zynq-ebaz4203.dtb

cp -f "$KOUT/arch/arm/boot/zImage" "$KRES/zImage"
cp -f "$KOUT/arch/arm/boot/dts/xilinx/zynq-ebaz4203.dtb" "$KRES/ebaz.dtb"
cp -f "$REPO_ROOT/linux/ebaz4203.dts" "$KRES/ebaz.dts"

if [[ -x "$DIST/mkimage" ]]; then
    "$DIST/mkimage" -A arm -O linux -T kernel -C none -a 0x00008000 -e 0x00008000 \
        -n "Linux-${KVER}-ebaz4203" -d "$KRES/zImage" "$KRES/uImage"
else
    "$PY" - "$KRES/zImage" "$KRES/uImage" "Linux-${KVER}-ebaz4203" <<'PYEOF'
import sys, struct, time, zlib
zimg, out, name = sys.argv[1], sys.argv[2], sys.argv[3]
data = open(zimg, "rb").read()
hdr = struct.pack(">IIIIIIIBBBB32s", 0x27051956, 0, int(time.time()), len(data), 0x00008000, 0x00008000,
                  zlib.crc32(data) & 0xFFFFFFFF, 5, 2, 2, 0, name.encode()[:31])
hdr = hdr[:4] + struct.pack(">I", zlib.crc32(hdr) & 0xFFFFFFFF) + hdr[8:]
open(out, "wb").write(hdr + data)
PYEOF
fi

cp -f "$KRES/uImage" "$DIST/uImage"
cp -f "$KRES/ebaz.dtb" "$DIST/ebaz.dtb"
cp -f "$KRES/ebaz.dts" "$DIST/ebaz.dts"
echo "Built: $KRES/uImage and $KRES/ebaz.dtb (copied to dist/)"
