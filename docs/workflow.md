# Daily workflow

Use `./dev.sh` on Linux (or legacy `.\dev.ps1` on Windows) for the commands below. Run it without
arguments to list tasks. It delegates to the scripts in `tools/`, `linux/`, and `platform/`, which
can also be run directly.

## The loop

```bash
./dev.sh sim              # 1. change RTL, simulate. Always before a build.
./dev.sh build            # 2. bitstream (~25 min). Refuses to write one that misses timing.
./dev.sh apps             # 3. if programs or the boot setup changed
./dev.sh boot             # 4. reboots the board into the new bitstream + Linux (~1 min, hands-free)
./dev.sh test             # 5. hardware regression (~2 min)
```

`boot` reboots our Linux over telnet. If the board is anywhere else (factory Linux, a hang), it resets it
over native JTAG (`hw_server`/`xsdb`). Without JTAG, add `--wait-reset` and press RESET.

## On the board

```bash
./dev.sh sh "uname -a" "ebazctl pins"     # commands on the board's Linux (telnet)
./dev.sh run ditherpwm test               # compile apps/ditherpwm.c, send it, run it
./dev.sh console                          # interactive 115200 serial console (USB-TTY)
telnet 192.168.2.20                         # interactive shell, no password
http://192.168.2.20/                        # dashboard: LEDs, Ethernet tap, packet engine, node, pins, UART/SPI/I2C
```

Programs baked into the boot image: `ebazctl` (pins, peripheral mux, SPI, network tap, selftest), `pkt`
(packet engine), `node` (FPGA network node), `ditherpwm`, `webdash`, plus BusyBox (`devmem`,
`i2cdetect`, `microcom`, `tftp`, ...). The dashboard drains both UARTs and the packet log while it runs;
`killall webdash` before using those from a shell.

## Writing a board program

1. Create `apps/name.c`. Include `ebaz_pl.h` for the FPGA registers (`pl_open()`, `pl_rd()`, `pl_wr()`).
2. `./dev.sh run name args`. It is compiled on the PC with a pinned Zig into a static ARM binary (musl,
   hard-float), which runs on the old 4.6 kernel.
3. To bake it into the boot image, add it to the list in `linux/make_boot.py`, then `./dev.sh apps`.

A web page `apps/name.html` next to `name.c` is embedded as `PAGE[]` (see `webdash`).

## Adding hardware to the FPGA

The design is one block design (`platform/build.tcl`): the PS, an AXI interconnect, BRAM, two UARTLites
and our Verilog block `ebaz_pl` at `0x43C00000`, which contains everything else.

1. Write the module in `platform/rtl/`. Give it the register-bus ports the others use
   (`wr, wa, wd, ra, rd`; `rd` valid two cycles after `ra`).
2. Instantiate it in `platform/rtl/ebaz_pl.v` and give it an address range in the read mux there (the
   window is 4 KiB; the map is in [registers.md](registers.md)).
3. Add tests to `platform/sim/tb_ebaz_pl.v`, run `./dev.sh sim`.
4. Pins: add constraints to `platform/ebaz4203.xdc`, or drive pads through the router in `ebaz_pl.v`.
5. `./dev.sh build`, then add the registers to `apps/ebaz_pl.h` and [registers.md](registers.md).

**Timing is the constraint to respect.** The design closes at 125 MHz with about 0.16 ns to spare.
Register anything that fans out widely, keep comparisons and adders in their own pipeline stage, and
consider a slower clock of its own for big blocks. The build stops if timing fails; the report is in
`dist/ebaz_base_timing.rpt`.

## JTAG and the logic analyzer

```bash
./dev.sh jtag scan                 # ARM DAP + FPGA on the chain
./dev.sh jtag program [file.bit]   # load the FPGA over JTAG, also from a cold board
./dev.sh jtag reset                # Zynq system reset + clear DBGVCR vector catch
./dev.sh jtag cleanup              # clear DBGVCR vector catch without resetting
./dev.sh build --ila               # bitstream with a logic analyzer on every mark_debug signal
./dev.sh jtag ila mrx              # capture a received Ethernet frame and decode it (mtx: sent; node: node states)
```

`tools/jtag.sh` manages `hw_server` automatically and stops it on exit so the USB JTAG cable is
not left claimed and ARM reset vector catch is not left armed. To use an XVC server instead of a
native USB JTAG cable, set `EBAZ_XVC_URL=localhost:2542`.

To watch other signals: add `(* mark_debug = "true" *)` to a register in the RTL (not to an `ASYNC_REG`
flop; Vivado drops the mark there, so probe a registered copy) and rebuild with `--ila`. Each signal group
becomes one probe; the capture is saved as `dist/ila.csv` (4096 samples of 8 ns). Triggers are set in
`tools/ila.tcl`.

## FPGA networking from the PC

```bash
./dev.sh sh "node on"                      # the FPGA answers at 192.168.2.21 (off after every boot)
ping 192.168.2.21
./dev.sh regs id                           # read FPGA registers over UDP, no CPU involved
./dev.sh regs watch                        # live Ethernet counters from the fabric
./dev.sh stream --period-us 1000           # telemetry the FPGA sends on its own
.venv/bin/python tools/netcmd.py duty 0.25 # command executed by the packet engine
```

## Legacy Pico firmware

The original Pico serial/XVC firmware and Windows build script remain in `pico/xvc-firmware` and
`pico/build-firmware.ps1` for reference.

## Where things go

- Sources: `platform`, `apps`, `linux`, `tools`, `pico`, `docs`, `board`, `legacy`, `dev.sh`, `dev.ps1`.
- `dist/` is generated: bitstreams and reports, `uImage`, `ebaz.dtb`/`.dts`, `initramfs.uimg`,
  `apps/`, `ila.csv`, `logs/` (every boot's console log), `cache/`.
- Scratch outside the repo: Vivado builds, JTAG logs, and the Zig toolchain live under
  `${XDG_CACHE_HOME:-~/.cache}/EBAZ4203` (override with `EBAZ_CACHE`).
- `backup/` holds the factory NAND. Never delete it.
