#!/usr/bin/env python3
"""Flash the complete standalone EBAZ4203 system into the 128 MiB NAND via U-Boot + TFTP.

NAND layout (all aligned to 128 KiB = 0x20000 erase blocks):
    0x0000000 - 0x0400000  (4 MiB)   BOOT.BIN       (FSBL + ebaz_base.bit + u-boot)
    0x0400000 - 0x1000000  (12 MiB)  uImage         (Linux 6.6.166 LTS)
    0x1000000 - 0x1040000  (256 KiB) ebaz.dtb       (EBAZ4203 device tree)
    0x1040000 - 0x1440000  (4 MiB)   initramfs.uimg (BusyBox + board tools)

Backs up the existing 3 MiB NAND boot area (0x0000000..0x0300000) first unless --no-backup is passed.
Every partition is CRC32-verified after TFTP load into RAM AND after NAND readback.
"""
import argparse, os, re, sys, time, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ebaz

DIST = os.path.join(ebaz.ROOT, "dist")
RAM_LOAD = "0x4000000"
RAM_READ = "0x6000000"
RAM_BAK = "0x8000000"

PARTITIONS = [
    ("BOOT.BIN", 0x0000000, 0x0400000),
    ("uImage", 0x0400000, 0x0C00000),
    ("ebaz.dtb", 0x1000000, 0x0040000),
    ("initramfs.uimg", 0x1040000, 0x0400000),
]


def parse_crc(out):
    m = re.search(r"==> ([0-9a-fA-F]{8})\s*$", out, re.M)
    return m.group(1).lower() if m else None


def file_crc(path):
    with open(path, "rb") as f:
        return "%08x" % (zlib.crc32(f.read()) & 0xFFFFFFFF)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--no-backup", action="store_true", help="skip backing up existing 0x0..0x300000 boot region")
    ap.add_argument("--backup-tag", default="pre-flash-" + time.strftime("%Y%m%d"))
    ap.add_argument("--port", default=None)
    args = ap.parse_args()

    # Pre-flight checks before touching the board or NAND.
    for name, off, part_sz in PARTITIONS:
        path = os.path.join(DIST, name)
        if not os.path.isfile(path):
            sys.exit(f"missing {path} (run ./dev.sh build, ./dev.sh uboot, ./dev.sh kernel, ./dev.sh apps, ./dev.sh bootbin)")
        sz = os.path.getsize(path)
        if sz == 0 or sz > part_sz:
            sys.exit(f"{name} size {sz} bytes does not fit in partition 0x{off:x} (+0x{part_sz:x})")

    backup_dir = os.path.join(ebaz.ROOT, "backup", args.backup_tag)
    srv = ebaz.Tftpd(DIST, upload_dir=backup_dir)
    srv.start()

    con = ebaz.Console(args.port)
    con.to_uboot()
    ebaz.board_network(con)

    # Confirm NAND is detected BEFORE erasing anything.
    info = con.run("nand info", 15)
    print(f"=== nand info ===\n{info}\n", flush=True)
    if "Device 0: nand0" not in info or ("KiB" not in info and "MiB" not in info):
        sys.exit("NAND not detected by U-Boot; aborting before any erase")

    # Back up the existing 3 MiB boot region (LiteX FSBL/BIOS) once.
    bak_file = os.path.join(backup_dir, "nand-boot-orig.bin")
    if not args.no_backup:
        if os.path.isfile(bak_file):
            print(f"backup already exists: {bak_file} (skipping dump)", flush=True)
        else:
            print(f"backing up existing NAND 0x0000000..0x0300000 -> {bak_file} ...", flush=True)
            out = con.run(f"nand read {RAM_BAK} 0x0 0x300000", 60)
            if "OK" not in out:
                sys.exit(f"backup nand read failed:\n{out}")
            board_crc = parse_crc(con.run(f"crc32 {RAM_BAK} 0x300000", 30))
            con.run(f"tftpput {RAM_BAK} 0x300000 nand-boot-orig.bin", 120)
            if not os.path.isfile(bak_file):
                sys.exit(f"backup tftpput failed; server log: {srv.log}")
            local_crc = file_crc(bak_file)
            if board_crc != local_crc:
                sys.exit(f"backup CRC mismatch: board={board_crc} local={local_crc}")
            print(f"  backup OK (3145728 B, crc32={local_crc})", flush=True)

    # Erase, write, and verify each partition via CRC32 readback.
    for name, off, part_sz in PARTITIONS:
        path = os.path.join(DIST, name)
        sz = os.path.getsize(path)
        write_sz = (sz + 0x7FF) & ~0x7FF  # align up to 2048-byte NAND page
        want_crc = file_crc(path)
        print(f"flashing {name:16s}  off=0x{off:07x}  size={sz:>8} B (write 0x{write_sz:x})  crc={want_crc}", flush=True)

        # Pad the RAM tail up to write_sz with 0xFF before tftpboot writes 0..sz.
        if write_sz > sz:
            con.run(f"mw.b 0x{int(RAM_LOAD, 16) + sz:x} 0xff 0x{write_sz - sz:x}", 10)

        got = ebaz.tftp_get(con, name, RAM_LOAD, timeout=60)
        if got != sz:
            sys.exit(f"TFTP failed for {name}: got {got}, expected {sz}; log={srv.log[-3:]}")

        ram_crc = parse_crc(con.run(f"crc32 {RAM_LOAD} 0x{sz:x}", 30))
        if ram_crc != want_crc:
            sys.exit(f"RAM CRC mismatch for {name}: got {ram_crc}, expected {want_crc}")

        out = con.run(f"nand erase 0x{off:x} 0x{part_sz:x}", 90)
        if "OK" not in out:
            sys.exit(f"nand erase failed for {name}:\n{out}")

        out = con.run(f"nand write {RAM_LOAD} 0x{off:x} 0x{write_sz:x}", 120)
        if "OK" not in out:
            sys.exit(f"nand write failed for {name}:\n{out}")

        out = con.run(f"nand read {RAM_READ} 0x{off:x} 0x{sz:x}", 90)
        if "OK" not in out:
            sys.exit(f"nand readback failed for {name}:\n{out}")

        rb_crc = parse_crc(con.run(f"crc32 {RAM_READ} 0x{sz:x}", 30))
        if rb_crc != want_crc:
            sys.exit(f"NAND readback CRC mismatch for {name}: got {rb_crc}, expected {want_crc}")

        print(f"  OK {name} (ram={ram_crc} nand={rb_crc})", flush=True)

    print(f"\nNAND flash complete: {len(PARTITIONS)}/{len(PARTITIONS)} partitions verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
