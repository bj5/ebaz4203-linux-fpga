# EBAZ4203 (Linux FPGA + Mainline Linux 6.6 LTS)

FPGA and embedded Linux development on a repurposed EBAZ4203 mining controller,
migrated to a native Linux toolchain with **U-Boot v2024.10**, **Linux 6.6.166 LTS**,
**native USB JTAG**, **USB-TTY serial console**, **TFTP RAM boot**, and **standalone
NAND boot**.

The board has a Xilinx Zynq-7010, two Cortex-A9 cores, 512 MiB DDR3, 128 MiB NAND,
and 100 Mbit Ethernet. This repository contains the FPGA design, mainline U-Boot and
Linux builders, board programs, NAND flasher, and Linux host tools (with legacy Windows
PowerShell scripts and Raspberry Pi Pico JTAG/UART firmware kept for reference).

[Setup guide](docs/getting-started.md) · [Hardware and wiring](docs/hardware.md) ·
[Daily workflow](docs/workflow.md) · [Register map](docs/registers.md) ·
[Test results](docs/status.md)

<img width="3000" height="4000" alt="unnamed22" src="https://github.com/user-attachments/assets/5b7589c0-0511-4a62-8f83-a8208b5d6f74" />

## What it does

| Component | Capabilities |
| --- | --- |
| FPGA base design | Keeps Ethernet connected to the CPU; routes 42 header pins and two LEDs; provides four dithered PWM channels, two UARTs, I2C, and SPI |
| Linux environment | Mainline U-Boot v2024.10, Linux 6.6.166 LTS kernel, custom EBAZ4203 device tree, BusyBox 1.37.0 initramfs, telnet console, and web dashboard (plus stock Linux 4.6 fallback) |
| Standalone NAND boot | Packages `FSBL + ebaz_base.bit + u-boot` into `BOOT.BIN` and flashes kernel, DTB, and initramfs to NAND with CRC32 readback verification |
| Ethernet experiments | Frame counters and capture, packet matching, hardware timestamps, triggers, and commands carried in packets |
| Independent FPGA network node | ARP, ping, UDP echo, register access, and telemetry handled in logic without the CPU |
| Debug tools | Native USB JTAG programming, reset, and RAM U-Boot loading (plus legacy Pico XVC), Vivado ILA capture, and Ethernet frame decoding |

The Ethernet PHY is wired to the FPGA, so the fabric must provide the path between
the PHY and the CPU's Ethernet controller. Keep that path in place when modifying
the design. See the [hardware notes](docs/hardware.md#ethernet-phy-verified).

## First setup (Linux)

The Linux workflow uses **Bash, Vivado ML 2025.2 (with AMD ARM GCC 13.4.0), and
Python 3 (`.venv`)**. You will also need the board's 12 V supply, Ethernet on the
local `192.168.2.0/24` LAN (overrideable via env vars), a native USB JTAG cable
(Digilent FT232H / Xilinx), and a USB-TTY adapter (CP2102).

```bash
git clone https://github.com/bj5/ebaz4203-linux-fpga.git
cd ebaz4203-linux-fpga
python3 -m venv .venv
.venv/bin/python -m pip install -r tools/requirements.txt
```

Follow the [setup guide](docs/getting-started.md) for JTAG/USB-TTY permissions,
network overrides (`EBAZ_HOST_IP`, `EBAZ_BOARD_IP`, `EBAZ_NODE_IP`), and UDP port 69
(TFTP) access. The serial console is auto-detected from `/dev/serial/by-id/*` (skipping
Digilent/Xilinx/JTAG interfaces); override it with `EBAZ_PORT` if needed.

Once configured:

```bash
./dev.sh doctor     # Check tools, JTAG, USB-TTY, network, and permissions
./dev.sh uboot      # Cross-compile mainline U-Boot v2024.10 ELF + mkimage
./dev.sh kernel     # Cross-compile mainline Linux 6.6.166 LTS kernel + DTB
./dev.sh sim        # Run the FPGA self-checking RTL simulation
./dev.sh build      # Build the FPGA bitstream (Vivado 2025.2)
./dev.sh apps       # Build board programs and boot images (uImage, dtb, initramfs)
./dev.sh boot       # Load bitstream + U-Boot via JTAG, pull Linux over TFTP into RAM
./dev.sh bootbin    # Package FSBL + bitstream + U-Boot into dist/BOOT.BIN
./dev.sh flash      # Flash BOOT.BIN + kernel + DTB + initramfs to NAND (CRC-verified)
./dev.sh test       # Run the 7-point hardware regression checks
```

> **Note:** `./dev.sh flash` is the **only** command that writes to NAND. Every other
> command stays strictly in RAM. If your board still has factory firmware in NAND,
> `./dev.sh backup` performs a read-only dump of the stock partitions first.

## Standalone NAND layout

`./dev.sh flash` backs up the previous 3 MiB boot area (`0x0000000..0x0300000`) to
`backup/pre-flash-<date>/nand-boot-orig.bin`, erases each partition, writes page-aligned
data, and checks CRC32 both in RAM and after NAND readback:

| Partition | Offset | Size | File |
| --- | --- | --- | --- |
| `boot` | `0x0000000` | `4 MiB` | `dist/BOOT.BIN` (`fsbl.elf` + `ebaz_base.bit` + `u-boot`) |
| `kernel` | `0x0400000` | `12 MiB` | `dist/uImage` (`Linux 6.6.166 LTS`) |
| `dtb` | `0x1000000` | `256 KiB` | `dist/ebaz.dtb` |
| `initramfs` | `0x1040000` | `4 MiB` | `dist/initramfs.uimg` |

## Using the board

| Address | Purpose |
| --- | --- |
| `192.168.2.239` | PC (auto-detected `192.168.2.x`): TFTP server and development tools |
| `192.168.2.20` | Linux: telnet console and dashboard at `http://192.168.2.20/` |
| `192.168.2.21` | FPGA network node, enabled with `node on` after each boot |

```bash
./dev.sh sh "uname -a" "ebazctl pins"  # Run commands on Linux
./dev.sh run ditherpwm test            # Compile, transfer, and run a board program
./dev.sh jtag scan                     # Check the JTAG chain
./dev.sh jtag program dist/ebaz_base.bit  # Program the PL over native JTAG (~1.1 s)
./dev.sh jtag uboot                    # Reset PS, fix SLCR/PL310, load U-Boot + PL
./dev.sh console                       # Interactive 115200 serial console
./dev.sh sh "node on"                  # Enable the FPGA network node
./dev.sh regs id                       # Read FPGA registers over UDP
./dev.sh regs watch                    # Watch Ethernet counters
./dev.sh stream --period-us 1000       # Stream hardware telemetry at 1 kHz
```

Run `./dev.sh` for all commands. The [workflow guide](docs/workflow.md) covers
adding peripherals, writing board programs, capturing ILA traces, and streaming
telemetry. Register addresses are in the [register map](docs/registers.md).

## Current state and verified results

Verified on local Linux host (Vivado 2025.2, Digilent FT232H JTAG, CP2102 USB-TTY,
LAN `192.168.2.0/24`):

- **FPGA build & simulation:** `ebaz_pl` self-checking simulation passes (`ALL TESTS PASSED`); Vivado 2025.2 bitstream closes timing at 125 MHz (`WNS = +0.025 ns`, `WHS = +0.050 ns`, LUT 44.9%, FF 28.8%, BRAM 10.0%).
- **Native JTAG:** `ebaz_base.bit` programs in **~1.08 s**; `jtag_uboot.tcl` cleanly disables PL310 L2 cache left enabled by LiteX FSBL and configures `FCLK0`/`FCLK3`/`GEM0` EMIO clocks.
- **Boot & standalone NAND:** Mainline **U-Boot v2024.10** + **Linux 6.6.166 LTS** boot in ~27 s over JTAG/TFTP and autonomously from NAND (`reboot -f` back up on `192.168.2.20` in **37 s** without JTAG, TFTP, or SD card).
- **Hardware regression (`./dev.sh test`):** **7/7 passed** on standalone NAND boot (`PL block`, `ebazctl selftest`, `pkt selftest`, `ping 192.168.2.21` 5/5, UDP register access, UDP echo 500/500, 1 kHz telemetry stream 3253/3253 packets with 0 lost).
- **Known limits:**
  - Only DATA3 pins 19/20 and the LEDs have been physically verified; other header assignments are candidates from the EBAZ4205 map. UART, I2C, and SPI self-tests use internal loopbacks.
  - The FPGA network node has a single reply buffer.
  - XADC temperature/voltage conversion does not complete on this board. Programming via Linux `/dev/xdevcfg` hangs; use U-Boot or JTAG.

See [troubleshooting](docs/troubleshooting.md) for known failure modes and fixes,
[status.md](docs/status.md) for upstream recorded results, and
[roadmap](docs/roadmap.md) for planned work.

## Repository layout

| Path | Contents |
| --- | --- |
| [`platform/`](platform/) | Verilog RTL, self-checking simulation (`run_sim.sh` / `run_sim.ps1`), Vivado build script, and XDC constraints |
| [`apps/`](apps/) | Board C programs, web dashboard, and register definitions |
| [`linux/`](linux/) | `ebaz4203.dts`, `ebaz4203_kernel.fragment`, initramfs builder, and boot image assembler |
| [`tools/`](tools/) | Native JTAG/ILA helpers, U-Boot/Linux/`BOOT.BIN` builders, NAND flasher, TFTP boot, UDP clients, and regression tests |
| [`pico/`](pico/) | Legacy Pico serial/JTAG firmware and its Windows build script |
| [`board/`](board/) | Factory device tree and kernel configuration |
| [`docs/`](docs/) | Setup, hardware, workflow, register map, test results, and troubleshooting |
| [`legacy/`](legacy/) | Small bring-up designs for loading a bitstream and testing AXI, GPIO, and UART |
| [`dev.sh`](dev.sh) | Entry point for Linux development commands (`dev.ps1` for legacy Windows) |

Generated outputs (`dist/`), cross-compiled U-Boot/Linux trees (`build/`), NAND dumps
(`backup/`), and the Python virtualenv (`.venv/`) are excluded from Git. Vivado
scratch files and the Zig toolchain live under `${XDG_CACHE_HOME:-~/.cache}/EBAZ4203`
(override with `EBAZ_CACHE`).

## Hardware precautions

- **Pins 1 and 2 of every DATA header carry 12 V. (AMENDMENT: the DATA2/DATA3 plugs have 3.3 V, not 12 V, on those pins.)** Logic signals are 3.3 V and are not 5 V tolerant. Check the [pin map](docs/hardware.md#header-pins) before connecting anything.
- `./dev.sh flash` erases and writes NAND flash; keep a verified backup in `backup/` off this PC before flashing.
- Development services (`telnetd`, `webdash`, UDP register writes when enabled) have no authentication; only use them on a trusted local network.
- After a JTAG session, reset via `./dev.sh jtag reset` (or `cleanup`) or boot via `./dev.sh boot` to avoid the documented ARM reset-vector-catch issue.

## References and upstream work

- Built on [phase0noise/EBAZ4203_FPGA](https://github.com/phase0noise/EBAZ4203_FPGA).
- Mainline [U-Boot](https://github.com/u-boot/u-boot) (`v2024.10`) and [Linux LTS](https://www.kernel.org/) (`6.6.166`).
- [xjtuecho/EBAZ4205 wiki](https://github.com/xjtuecho/EBAZ4205/wiki) and [KeitetsuWorks/EBAZ4205](https://github.com/KeitetsuWorks/EBAZ4205) (MIT) provided starting points for pin and PHY information.
- The legacy Pico JTAG firmware is adapted from [kholia/xvc-pico](https://github.com/kholia/xvc-pico) (MIT).
- The initramfs uses Debian's static BusyBox package.
