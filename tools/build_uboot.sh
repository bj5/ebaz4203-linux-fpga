#!/usr/bin/env bash
# Cross-compile mainline U-Boot v2024.10 for EBAZ4203 RAM boot via JTAG/TFTP.
# Output: dist/u-boot (ELF for xsdb `dow`) and dist/mkimage.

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

UBOOT_SRC="$EBAZ_BUILD_DIR/u-boot"
UBOOT_OUT="$EBAZ_BUILD_DIR/u-boot-build"
DIST="$REPO_ROOT/dist"

mkdir -p "$EBAZ_BUILD_DIR/cache" "$UBOOT_OUT" "$DIST"

if [[ ! -d "$UBOOT_SRC/.git" ]]; then
    git clone --depth 1 --branch v2024.10 https://github.com/u-boot/u-boot.git "$UBOOT_SRC"
fi

# Add minimal EBAZ4203 DTS (512 MiB DDR3, UART1 console, GEM0 MII EMIO, no NAND).
cat >"$UBOOT_SRC/arch/arm/dts/zynq-ebaz4203.dts" <<'DTSEOF'
// SPDX-License-Identifier: GPL-2.0+
/dts-v1/;
/include/ "zynq-7000.dtsi"

/ {
	model = "EBAZ4203";
	compatible = "xlnx,zynq-7000";

	aliases {
		ethernet0 = &gem0;
		serial0 = &uart1;
	};

	memory@0 {
		device_type = "memory";
		reg = <0x0 0x20000000>;
	};

	chosen {
		stdout-path = "serial0:115200n8";
	};

	gem0_emio_clk: gem0-emio-clk {
		compatible = "fixed-clock";
		#clock-cells = <0>;
		clock-frequency = <25000000>;
	};
};

&clkc {
	clocks = <&gem0_emio_clk>;
	clock-names = "gem0_emio_clk";
};

&uart1 {
	status = "okay";
};

&gem0 {
	status = "okay";
	phy-mode = "mii";
	local-mac-address = [00 0a 35 00 01 22];

	ethernet-phy@0 {
		reg = <0>;
	};
};

&smcc {
	status = "okay";
};

&nfc0 {
	status = "okay";

	nand@0 {
		reg = <0>;
	};
};
DTSEOF

if ! grep -q 'zynq-ebaz4203.dtb' "$UBOOT_SRC/arch/arm/dts/Makefile"; then
    sed -i 's/zynq-zed\.dtb \\/zynq-zed.dtb \\\n\tzynq-ebaz4203.dtb \\/' "$UBOOT_SRC/arch/arm/dts/Makefile"
fi

export ARCH=arm
export CROSS_COMPILE="$CROSS"

make -C "$UBOOT_SRC" O="$UBOOT_OUT" xilinx_zynq_virt_defconfig

FRAG="$UBOOT_OUT/ebaz4203.fragment"
cat >"$FRAG" <<'CFGEOF'
CONFIG_DEFAULT_DEVICE_TREE="zynq-ebaz4203"
CONFIG_OF_EMBED=y
# CONFIG_OF_SEPARATE is not set
# CONFIG_OF_BOARD is not set
CONFIG_OF_LIST="zynq-ebaz4203"
CONFIG_SYS_PROMPT="zynq-uboot> "
CONFIG_BOOTDELAY=2
CONFIG_USE_PREBOOT=y
CONFIG_PREBOOT="mw.l f8000008 df0d; mw.l f8000170 00100d00; mw.l f80001a0 00202000; mw.l f8000138 00000011; mw.l f8000140 00000041; mw.l f800012c 016c004d; mw.l f8000900 0000000f; mw.l f8000240 00000000; mw.l f8000004 767b; mw.l e000a284 0; mw.l e000a2c4 0; mw.l e000a288 0; mw.l e000a2c8 0"
CONFIG_USE_BOOTCOMMAND=y
CONFIG_BOOTCOMMAND="nand read 0x2080000 0x400000 0xc00000 && nand read 0x2000000 0x1000000 0x20000 && nand read 0x4000000 0x1040000 0x400000 && bootm 0x2080000 0x4000000 0x2000000"
CONFIG_ENV_IS_NOWHERE=y
# CONFIG_ENV_IS_IN_NAND is not set
# CONFIG_ENV_IS_IN_FAT is not set
# CONFIG_ENV_IS_IN_SPI_FLASH is not set
# CONFIG_ENV_IS_IN_EXT4 is not set
# CONFIG_ENV_IS_IN_MMC is not set
# CONFIG_SPL is not set
# CONFIG_EFI_CAPSULE_FIRMWARE_MANAGEMENT is not set
# CONFIG_SET_DFU_ALT_INFO is not set
# CONFIG_BINMAN is not set
CONFIG_MTD_RAW_NAND=y
CONFIG_NAND_ZYNQ=y
CONFIG_CMD_NAND=y
CONFIG_SYS_NAND_ONFI_DETECTION=y
CONFIG_CMD_TFTPBOOT=y
CONFIG_CMD_TFTPPUT=y
CONFIG_CMD_PING=y
CONFIG_CMD_FPGA=y
CONFIG_FPGA_XILINX=y
CONFIG_FPGA_ZYNQPL=y
CONFIG_CMD_BOOTM=y
CONFIG_CMD_BOOTZ=y
CONFIG_LEGACY_IMAGE_FORMAT=y
CONFIG_SYS_BOOTM_LEN=0x04000000
CONFIG_ZYNQ_GEM=y
CONFIG_PHY_ICPLUS=y
CONFIG_NET_RANDOM_ETHADDR=y
CFGEOF

"$UBOOT_SRC/scripts/kconfig/merge_config.sh" -m -O "$UBOOT_OUT" "$UBOOT_OUT/.config" "$FRAG"
make -C "$UBOOT_SRC" O="$UBOOT_OUT" olddefconfig
make -C "$UBOOT_SRC" O="$UBOOT_OUT" -j"$(nproc)" u-boot
make -C "$UBOOT_SRC" O="$UBOOT_OUT" -j"$(nproc)" tools-only

cp -f "$UBOOT_OUT/u-boot" "$DIST/u-boot"
cp -f "$UBOOT_OUT/tools/mkimage" "$DIST/mkimage"
echo "Built: $DIST/u-boot and $DIST/mkimage"
