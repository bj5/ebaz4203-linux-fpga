#!/usr/bin/env python3
"""Receive the telemetry stream the FPGA sends on its own (network node, platform/rtl/ebaz_netnode.v).

    python tools/fpgastream.py [--period-us 1000] [--regs 0x00c,0x110,0x140,0x630] [--seconds 10]

Sets the stream up through the board's Linux (telnet + devmem, once), then listens on this host's
port 4245. Every packet is built and sent by logic: no CPU is involved per packet. The
timestamps are the fabric's own 8 ns counter, so the spacing shows how regular the hardware is.
"""
import argparse, os, re, socket, struct, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ebaz

NODE_IP = os.environ.get("EBAZ_NODE") or os.environ.get("EBAZ_NODE_IP") or "192.168.2.21"
NAMES = {0x00C: "cycles", 0x110: "tap rx frames", 0x114: "tap rx bytes", 0x140: "tap tx frames",
         0x144: "tap tx bytes", 0x630: "node latency", 0x618: "node pings", 0x30C: "net PWM duty"}


def host_mac(ip):
    if os.name == "nt":
        out = subprocess.run(["powershell", "-NoProfile", "-Command",
                              f"(Get-NetIPAddress -IPAddress {ip} | Get-NetAdapter).MacAddress"],
                             capture_output=True, text=True).stdout.strip()
        if not out:
            sys.exit(f"could not determine MAC address for {ip}")
        return bytes.fromhex(out.replace("-", ""))
    out = subprocess.run(["ip", "-o", "-4", "addr", "show"], capture_output=True, text=True, check=True).stdout
    m = re.search(rf"^\d+:\s+(\S+)\s+inet\s+{re.escape(ip)}/", out, re.M)
    if not m:
        sys.exit(f"IP {ip} is not configured on any local interface (assign {ip}/24 or set EBAZ_HOST_IP)")
    iface = m.group(1)
    with open(f"/sys/class/net/{iface}/address") as f:
        mac_str = f.read().strip()
    return bytes.fromhex(mac_str.replace(":", ""))


def configure(regs, period_us, mac):
    sh = ebaz.LinuxShell(20)
    host_ip_u32 = struct.unpack("!I", socket.inet_aton(ebaz.HOST_IP))[0]
    cmds = ["node on"]
    cmds += [f"devmem 0x43C00648 32 0x{int.from_bytes(mac[:2], 'big'):04x}",
             f"devmem 0x43C0064C 32 0x{int.from_bytes(mac[2:], 'big'):08x}",
             f"devmem 0x43C00650 32 0x{host_ip_u32:08X}", "devmem 0x43C00654 32 4245",
             f"devmem 0x43C00644 32 {int(period_us * 125)}"]
    cmds += [f"devmem 0x{0x43C00680 + 4 * i:08X} 32 0x{a:03x}" for i, a in enumerate(regs)]
    cmds += [f"devmem 0x43C00640 32 0x{(len(regs) << 16) | 1:08x}"]
    for c in cmds: sh.run(c)


def stop():
    ebaz.LinuxShell(20).run("devmem 0x43C00640 32 0")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--period-us", type=float, default=1000)
    ap.add_argument("--regs", default="0x00c,0x110,0x140,0x630")
    ap.add_argument("--seconds", type=float, default=10)
    a = ap.parse_args()
    regs = [int(x, 0) for x in a.regs.split(",")][:16]

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 * 1024 * 1024)
    s.bind((ebaz.HOST_IP, 4245)); s.settimeout(0.5)
    s.sendto(b"keepalive", (NODE_IP, 4244))           # opens the firewall for the replies' direction
    configure(regs, a.period_us, host_mac(ebaz.HOST_IP))
    print(f"stream: {len(regs)} registers every {a.period_us} us from {NODE_IP}:4244 -> {ebaz.HOST_IP}:4245")
    t_end, last_ka = time.time() + a.seconds, 0
    n = lost = 0; prev_seq = prev_ts = None; gaps = []; last = None
    try:
        while time.time() < t_end:
            if time.time() - last_ka > 5: s.sendto(b"keepalive", (NODE_IP, 4244)); last_ka = time.time()
            try: d, src = s.recvfrom(2048)
            except socket.timeout: continue
            if d[:4] != b"EBTS": continue
            seq, ts = struct.unpack(">IQ", d[4:16])
            vals = struct.unpack(f">{(len(d) - 16) // 4}I", d[16:])
            if prev_seq is not None:
                lost += (seq - prev_seq - 1) & 0xFFFFFFFF
                gaps.append((ts - prev_ts) * 8e-3)
            prev_seq, prev_ts, last, n = seq, ts, vals, n + 1
            if n % max(1, int(250_000 / a.period_us)) == 1:   # print about 4 times a second
                print(f"seq {seq:>8}  t={ts * 8e-9:10.6f} s  " +
                      "  ".join(f"{NAMES.get(r, hex(r))}={v}" for r, v in zip(regs, vals)), flush=True)
    finally:
        stop()
    if not gaps: sys.exit("no stream packets received (node on? cable? firewall?)")
    gaps.sort()
    print(f"\n{n} packets, {lost} lost; hardware spacing min {gaps[0]:.3f} us, median {gaps[len(gaps) // 2]:.3f} us, "
          f"max {gaps[-1]:.3f} us (set {a.period_us} us)")


if __name__ == "__main__":
    main()
