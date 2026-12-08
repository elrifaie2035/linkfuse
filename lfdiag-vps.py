#!/usr/bin/env python3
# LinkFuse full load diagnosis - VPS side. Start this FIRST, then lfdiag.py on
# the node when it says so.
#   python3 lfdiag-vps.py [seconds, default 330]
# Full log: /root/lfdiag-vps.txt
import os, re, subprocess, sys, time

DUR = int(sys.argv[1]) if len(sys.argv) > 1 else 330
TUN = "lf0"
URL = "https://fsn1-speed.hetzner.com/10GB.bin"
LOG = open("/root/lfdiag-vps.txt", "w")


def out(s=""):
    print(s, flush=True)
    LOG.write(s + "\n")
    LOG.flush()


def dev_bytes(dev, d):
    try:
        return int(open("/sys/class/net/%s/statistics/%s_bytes" % (dev, d)).read())
    except Exception:
        return 0


def cpu():
    f = [int(x) for x in open("/proc/stat").readline().split()[1:]]
    return sum(f), f[3] + f[4], f[6]


def proc_cpu(name):
    try:
        pid = subprocess.check_output(["pidof", name]).split()[0].decode()
        f = open("/proc/%s/stat" % pid).read().rsplit(")", 1)[1].split()
        return int(f[11]) + int(f[12])
    except Exception:
        return 0


def cake():
    o = subprocess.run(["tc", "-s", "qdisc", "show", "dev", TUN], capture_output=True, text=True).stdout
    bw = re.search(r"bandwidth (\d+(?:\.\d+)?)([KMG]?)bit", o)
    mult = {"": 1e-6, "K": 1e-3, "M": 1, "G": 1000}
    bwm = float(bw.group(1)) * mult[bw.group(2)] if bw else 0
    dropped = re.search(r"dropped (\d+)", o)
    backlog = re.search(r"backlog (\d+)b", o)
    handle = re.search(r"qdisc cake ([0-9a-f]+:)", o)
    return bwm, int(dropped.group(1)) if dropped else 0, int(backlog.group(1)) if backlog else 0, handle.group(1) if handle else "-"


nic = subprocess.run(["ip", "route", "show", "default"], capture_output=True, text=True).stdout.split()
nic = nic[nic.index("dev") + 1] if "dev" in nic else "eth0"
ncpu = os.cpu_count()
out("LinkFuse VPS diagnosis %s (UTC), %d s, NIC %s, %d CPUs" % (time.strftime("%Y-%m-%d %H:%M:%S"), DUR, nic, ncpu))
bw, dr, bl, h = cake()
out("CAKE on %s now: %.0f Mbit (handle %s)" % (TUN, bw, h))

out("\n[1] VPS own download speed from the internet (10 s, no tunnel):")
o = subprocess.run(["curl", "-s", "-o", "/dev/null", "--max-time", "10", "-w", "%{speed_download}", URL], capture_output=True, text=True)
out("  %.0f Mbps" % (float(o.stdout or 0) * 8 / 1e6))

out("\n>>> NOW start the node test:  sudo python3 /usr/local/bin/lfdiag.py 300\n")
out("  sec  cake-limit  tunnel-out  nic-in  nic-out  cake-drops  backlog-KB  handle  cpu%  softirq%  lf-server%")
hz = os.sysconf("SC_CLK_TCK")
rows = []
prev = (time.time(), dev_bytes(TUN, "tx"), dev_bytes(nic, "rx"), dev_bytes(nic, "tx"), cake(), cpu(), proc_cpu("lf-server"))
t0 = prev[0]
handles = set()
while time.time() - t0 < DUR:
    time.sleep(10)
    now = (time.time(), dev_bytes(TUN, "tx"), dev_bytes(nic, "rx"), dev_bytes(nic, "tx"), cake(), cpu(), proc_cpu("lf-server"))
    dt = now[0] - prev[0]
    m = lambda a, b: (a - b) * 8 / dt / 1e6
    ct, ci, cs = now[5][0] - prev[5][0], now[5][1] - prev[5][1], now[5][2] - prev[5][2]
    busy, sirq = (100 * (1 - ci / ct), 100 * cs / ct) if ct else (0, 0)
    sv = 100 * (now[6] - prev[6]) / hz / dt
    r = dict(sec=int(now[0] - t0), limit=now[4][0], tun=m(now[1], prev[1]), nin=m(now[2], prev[2]), nout=m(now[3], prev[3]),
             drops=now[4][1] - prev[4][1], backlog=now[4][2] / 1024, handle=now[4][3], cpu=busy, sirq=sirq, srv=sv)
    handles.add(r["handle"])
    rows.append(r)
    out("  %3d  %9.0f  %10.0f  %6.0f  %7.0f  %10d  %10.0f  %6s  %4.0f  %8.1f  %10.0f" %
        (r["sec"], r["limit"], r["tun"], r["nin"], r["nout"], r["drops"], r["backlog"], r["handle"], busy, sirq, sv))
    prev = now

busy_rows = [r for r in rows if r["tun"] > 20]
out("\n[2] summary (while loaded: %d samples)" % len(busy_rows))
if busy_rows:
    a = lambda k: sum(r[k] for r in busy_rows) / len(busy_rows)
    out("  CAKE limit avg %.0f  min %.0f  max %.0f" % (a("limit"), min(r["limit"] for r in busy_rows), max(r["limit"] for r in busy_rows)))
    out("  tunnel out avg %.0f   NIC in avg %.0f   NIC out avg %.0f" % (a("tun"), a("nin"), a("nout")))
    out("  tunnel out / CAKE limit = %.0f%%" % (100 * a("tun") / a("limit") if a("limit") else 0))
    out("  CAKE drops total %d   CPU max %.0f%%  softirq max %.1f%%  lf-server max %.0f%% (%d cores)" %
        (sum(r["drops"] for r in busy_rows), max(r["cpu"] for r in busy_rows), max(r["sirq"] for r in busy_rows), max(r["srv"] for r in busy_rows), ncpu))
    out("  CAKE re-created during the test: %s" % ("YES (%s)" % ", ".join(sorted(handles)) if len(handles) > 1 else "no"))
    out("\n[3] automatic diagnosis")
    if a("limit") and a("tun") > 0.9 * a("limit"):
        out("  ! the tunnel runs AT the CAKE limit: the VPS shaper is what limits the speed")
    if max(r["cpu"] for r in busy_rows) > 85 or max(r["srv"] for r in busy_rows) > 85 * ncpu:
        out("  ! VPS CPU saturated")
    if a("nin") < a("tun") * 1.02 and a("limit") and a("tun") < 0.8 * a("limit"):
        out("  ! the VPS does not receive more from the internet: the source/VPS link is the limit")
try:
    j = subprocess.run(["journalctl", "-u", "lf-server", "--since", "-%ds" % (DUR + 30)], capture_output=True, text=True).stdout
    for l in [l for l in j.splitlines() if "[reorder]" in l or "[shaper]" in l][-8:]:
        out("  log: " + l.split("]: ", 1)[-1])
except Exception:
    pass
out("\nfull log: /root/lfdiag-vps.txt")
