# Getting started (Linux)

Set up a stock EBAZ4203 for FPGA development and Linux boot over Ethernet on Linux using
a native USB JTAG cable (e.g. Digilent FT232H) and a USB-TTY serial adapter (e.g. CP2102).
Legacy Windows/Pico scripts (`dev.ps1`, `tools/*.ps1`, `pico/`) are retained in the repo
for reference.

## 1. What you need

| Requirement | Purpose |
| --- | --- |
| EBAZ4203 board + 12 V supply | the board (the EBAZ4205 is a close sibling, see [hardware.md](hardware.md)) |
| Digilent/Xilinx USB JTAG cable | native JTAG via Vivado `hw_server` and `xsdb` (no Pico firmware needed) |
| USB-TTY serial adapter (e.g. CP2102) | 115200 8N1 serial console (`TX`/`RX`/`GND` to the board console header) |
| A spare Ethernet port on the PC and a cable | the board is wired straight to the PC |
| Vivado ML 2025.2 (Standard, free) | FPGA builds, simulation, JTAG, ILA (`XILINX_VIVADO` or `VIVADO_BIN`) |
| Python 3 + `venv` | all PC-side tools |

## 2. Wiring and permissions

Power the board from its own 12 V supply and connect grounds before plugging in the
USB-TTY adapter so it does not back-feed an unpowered board.

- **Serial console (USB-TTY):** connect `TX -> board RX`, `RX -> board TX`, `GND -> GND`.
  The Linux tools automatically select a non-JTAG `/dev/serial/by-id/*` device (such as
  `usb-Silicon_Labs_CP2102_...`), skipping Digilent/Xilinx/JTAG interfaces (note that a
  Digilent FT232H cable also creates a `/dev/ttyUSB*` node). Override with `EBAZ_PORT` if
  needed.
- **JTAG:** connect the board's JTAG header to the Digilent/Xilinx USB JTAG cable.
  Vivado discovers it automatically via `hw_server` (`open_hw_target`) and `xsdb`
  (`connect`). Override with `EBAZ_JTAG_TARGET` or use `EBAZ_XVC_URL` for legacy XVC.
- **User groups:** add your user to `dialout` (USB-TTY) and `plugdev` (USB JTAG) if you
  lack read/write access, then log out and back in:
  ```bash
  sudo usermod -aG dialout,plugdev "$USER"
  ```
- **Ethernet:** connect the board to the local `192.168.2.0/24` LAN. The Linux tools
  automatically detect this host's `192.168.2.x` IPv4 address (currently
  **`192.168.2.239`**); the board Linux uses **`192.168.2.20`** and the FPGA network
  node uses **`192.168.2.21`**. Override any of them with environment variables if needed.

## 3. Set up the Python environment and TFTP access

From the repository root:

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r tools/requirements.txt
```

`tools/ebaz.py` runs an embedded TFTP server on **UDP port 69**. On Linux, binding port 69
as a non-root user requires either lowering `ip_unprivileged_port_start` or granting
`CAP_NET_BIND_SERVICE`:

```bash
sudo sysctl -w net.ipv4.ip_unprivileged_port_start=69
```

(To persist across reboots, add `net.ipv4.ip_unprivileged_port_start=69` under
`/etc/sysctl.d/`.) If a host firewall (`ufw`/`nftables`) is active, allow inbound UDP 69
(and UDP 4245 for telemetry) from `192.168.2.20`/`192.168.2.21`.

Run `./dev.sh doctor` to verify Vivado, Python modules, USB-TTY, USB JTAG, host IP, and
UDP port 69 access.

## 4. Meet the board

Open the serial console at 115200 8N1 and power-cycle the board:

```bash
./dev.sh console
```

You will see the factory U-Boot, then `Hit 'd' to stop autoboot`. Without a key it boots
the factory Linux (a miner; you cannot log in). The boot tool stops it at U-Boot and loads
the development images into RAM.

## 5. Prepare U-Boot and Linux kernel (no factory NAND required)

If your board no longer has the factory U-Boot/Linux in NAND (for example, it boots
LiteX BIOS or another custom FSBL), cross-compile mainline **U-Boot v2024.10** and
**Linux 6.6.166 LTS** locally into `build/` (requires `arm-linux-gnueabihf-gcc`,
automatically detected from AMD/Vitis 2025.2 or `PATH`):

```bash
./dev.sh uboot    # builds dist/u-boot (ARM ELF for xsdb) and dist/mkimage
./dev.sh kernel   # builds build/kernel-out/uImage and ebaz.dtb (copied to dist/)
```

`tools/jtag_uboot.tcl` resets the PS so DDR3/UART1 stay initialized, cleans and
disables the PL310 L2 cache (left enabled by LiteX), configures SLCR clocks
(`FCLK0` ~123 MHz, `FCLK3` 25 MHz, `GEM0` EMIO), loads `dist/ebaz_base.bit` and
`dist/u-boot` over JTAG, and clears ARM reset vector catch — all strictly in RAM.

If your board still has the stock firmware in NAND, you can run `./dev.sh backup`
instead (read-only dump to `backup/stock-<date>/`, keep a copy off this PC).

## 6. Build and boot

```bash
./dev.sh sim      # simulate the FPGA design before building
./dev.sh build    # FPGA bitstream (~3 min on a fast host)
./dev.sh apps     # board programs + boot images (downloads Zig Linux x86_64 on first use)
./dev.sh boot     # into the board's RAM; loads U-Boot + bitstream via JTAG, images via TFTP
./dev.sh test     # 7 hardware checks
```

### Optional: Flash standalone system to NAND

To boot Linux 6.6.166 + `ebaz_base.bit` automatically at power-on without JTAG or TFTP,
run `./dev.sh flash` (which calls `tools/build_bootbin.sh` and `tools/flash_nand.py`,
backs up the previous 3 MiB boot area to `backup/pre-flash-<date>/`, and CRC32-verifies
every partition after readback):

| Partition | Offset | Size | File |
| --- | --- | --- | --- |
| `boot` | `0x0000000` | `4 MiB` | `dist/BOOT.BIN` (`fsbl.elf` + `ebaz_base.bit` + `u-boot`) |
| `kernel` | `0x0400000` | `12 MiB` | `dist/uImage` |
| `dtb` | `0x1000000` | `256 KiB` | `dist/ebaz.dtb` |
| `initramfs` | `0x1040000` | `4 MiB` | `dist/initramfs.uimg` |

> **Warning:** `./dev.sh flash` erases and writes NAND flash. All other commands
> remain strictly RAM-only.

After `boot`: `telnet 192.168.2.20`, the dashboard at `http://192.168.2.20/`, and
`ping 192.168.2.21` (the FPGA itself, after `./dev.sh sh "node on"`). Continue with
[workflow.md](workflow.md).

## Environment overrides

| Variable | Default | Purpose |
| --- | --- | --- |
| `VIVADO_BIN` / `XILINX_VIVADO` | auto-detected | Vivado install location |
| `EBAZ_PORT` | auto-detected non-JTAG `/dev/serial/by-id/*` | USB-TTY serial console path |
| `EBAZ_JTAG_TARGET` | auto-detected | specific Vivado `hw_target` URL |
| `EBAZ_XVC_URL` | unset | opt back into an XVC server (e.g. `localhost:2542`) |
| `EBAZ_HOST_IP` | auto-detected `192.168.2.x` (`192.168.2.239`) | host IP for TFTP and telemetry |
| `EBAZ_BOARD_IP` | `192.168.2.20` | board Linux IP |
| `EBAZ_NODE_IP` / `EBAZ_NODE` | `192.168.2.21` | FPGA network node IP |
| `EBAZ_CACHE` | `${XDG_CACHE_HOME:-~/.cache}/EBAZ4203` | build scratch, JTAG logs, and Zig cache |
| `EBAZ_ZIG` | auto-downloaded 0.17.1 | path to an existing `zig` binary |

## If it does not work

Start with [troubleshooting.md](troubleshooting.md). Common causes are missing UDP 69
bind permission, missing `192.168.2.x` host IP on the board network, and a board halted by
reset vector catch after a JTAG session (`./dev.sh jtag reset` clears it).
