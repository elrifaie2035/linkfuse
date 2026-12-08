#!/usr/bin/env python3
# LinkFuse full load diagnosis - NODE side.
# Run the VPS part first (lfdiag-vps.py), then this, at the same time:
#   sudo python3 /usr/local/bin/lfdiag.py [seconds, default 300]
# Output: one line every 10 s + a summary with an automatic diagnosis.
# Full log: /root/lfdiag-node.txt
import json, os, re, socket, subprocess, sys, threading, time, urllib.request

DUR = int(sys.argv[1]) if len(sys.argv) > 1 else 300
HOST = "fsn1-speed.hetzner.com"
URL = "https://%s/10GB.bin" % HOST
STREAMS = int(sys.argv[2]) if len(sys.argv) > 2 else 12
CFG = json.load(open("/etc/linkfuse/node.json"))
TOKEN = CFG["api_token"]
PORT = CFG.get("api_listen", ":8088").split(":")[-1]
TUN = CFG.get("tun", "lf0") or "lf0"
LOG = open("/root/lfdiag-node.txt", "w")


def out(s=""):
    print(s, flush=True)
    LOG.write(s + "\n")
    LOG.flush()


def stats():
    try:
        r = urllib.request.Request("http://127.0.0.1:%s/api/stats" % PORT, headers={"Authorization": "Bearer " + TOKEN})
        return json.load(urllib.request.urlopen(r, timeout=3))["cards"]
    except Exception:
        return []


def rx(dev):
    try:
        return int(open("/sys/class/net/%s/statistics/rx_bytes" % dev).read())
    except Exception:
        return 0


def cpu():
    f = [int(x) for x in open("/proc/stat").readline().split()[1:]]
    idle = f[3] + f[4]
    return sum(f), idle, f[6]  # total, idle+iowait, softirq


def proc_cpu(name):
    try:
        pid = subprocess.check_output(["pidof", name]).split()[0].decode()
        f = open("/proc/%s/stat" % pid).read().rsplit(")", 1)[1].split()
        return int(f[11]) + int(f[12])
    except Exception:
        return 0


def port_of(c):
    if c.get("iface"):
        return "ext"
    return c.get("entry") or "?"


ip = socket.gethostbyname(HOST)
resolve = ["--resolve", "%s:443:%s" % (HOST, ip)]


def raw(ns, secs):
    try:
        o = subprocess.run(["ip", "netns", "exec", ns, "curl", "-s", "-o", "/dev/null", "--max-time", str(secs),
                            "-w", "%{speed_download}"] + resolve + [URL], capture_output=True, text=True, timeout=secs + 10)
        return float(o.stdout or 0) * 8 / 1e6
    except Exception:
        return -1


out("LinkFuse diagnosis %s, %d s, %d streams" % (time.strftime("%Y-%m-%d %H:%M:%S"), DUR, STREAMS))
cards = stats()
up = [c for c in cards if c.get("up")]
ports = {}
for c in up:
    p = ports.setdefault(port_of(c), [0, 0])
    p[0] += 1
    p[1] += c.get("base_kbps", 0) / 1000
out("paths up: %d  " % len(up) + "  ".join("%s: %d paths %d Mbps" % (k, v[0], v[1]) for k, v in sorted(ports.items())))
nominal = sum(v[1] for v in ports.values())
ncpu = os.cpu_count()
out("node CPUs: %d" % ncpu)

# 1) raw tests, outside the tunnel
out("\n[1] raw speed outside the tunnel (before the load):")
ext = [c for c in up if c.get("iface")]
if ext:
    out("  external line #%d alone, 15 s: %.0f Mbps" % (ext[0]["id"], raw("lfcard-%d" % ext[0]["id"], 15)))
hs = [c for c in up if not c.get("iface") and not c.get("kind")]
for c in hs[:2]:
    out("  card #%d (%s) alone, 10 s: %.2f Mbps" % (c["id"], port_of(c), raw("lfcard-%d" % c["id"], 10)))

# 2) load through the tunnel
out("\n[2] load through the tunnel: %d downloads, %d s" % (STREAMS, DUR))
pings = []


def pinger():
    p = subprocess.Popen(["ping", "-D", "-i", "0.2", "-w", str(DUR), "10.9.0.1"], stdout=subprocess.PIPE, text=True)
    for line in p.stdout:
        m = re.search(r"\[(\d+\.\d+)\].*icmp_seq=(\d+).*time=([\d.]+)", line)
        if m:
            pings.append((float(m.group(1)), int(m.group(2)), float(m.group(3))))


threading.Thread(target=pinger, daemon=True).start()
dls = [subprocess.Popen(["curl", "-s", "--interface", TUN, "-o", "/dev/null", "--max-time", str(DUR + 5)] + [URL])
       for _ in range(STREAMS)]
time.sleep(3)

hz = os.sysconf("SC_CLK_TCK")
out("  sec  total   " + "  ".join("%6s" % k for k in sorted(ports)) + "   use%  cong(min/avg) srtt  ping avg/max  lost  cpu% softirq% lf-node%  ext: loss/used  srtt upQ  | slowest card")
rows = []
row_ext = []
prev = (time.time(), rx(TUN), {c["id"]: c for c in stats()}, cpu(), proc_cpu("lf-node"))
t0 = prev[0]
STEP = 10
while time.time() - t0 < DUR - 4:
    time.sleep(STEP)
    now = (time.time(), rx(TUN), {c["id"]: c for c in stats()}, cpu(), proc_cpu("lf-node"))
    dt = now[0] - prev[0]
    total = (now[1] - prev[1]) * 8 / dt / 1e6
    per = {k: 0.0 for k in ports}
    congs, srtts = [], []
    for i, c in now[2].items():
        if not c.get("up") or i not in prev[2]:
            continue
        per[port_of(c)] = per.get(port_of(c), 0) + (c["rx_bytes"] - prev[2][i]["rx_bytes"]) * 8 / dt / 1e6
        congs.append(c.get("congestion", 1))
        srtts.append(c.get("srtt_ms", 0))
    ct, ci, cs = (now[3][0] - prev[3][0]), (now[3][1] - prev[3][1]), (now[3][2] - prev[3][2])
    busy = 100 * (1 - ci / ct) if ct else 0
    sirq = 100 * cs / ct if ct else 0
    nodecpu = 100 * (now[4] - prev[4]) / hz / dt
    win = [p for p in pings if prev[0] <= p[0] < now[0]]
    pa = sum(p[2] for p in win) / len(win) if win else 0
    pm = max((p[2] for p in win), default=0)
    lost = (win[-1][1] - win[0][1] + 1 - len(win)) if len(win) > 1 else 0
    use = 100 * sum(per.values()) / nominal if nominal else 0
    exts = [c for c in now[2].values() if c.get("up") and c.get("iface")]
    extinfo = "%4.1f%%/%3d%% %5.0f %4.2f" % (exts[0].get("loss_pct", 0), exts[0].get("used_pct", 100), exts[0].get("srtt_ms", 0), exts[0].get("congestion", 1)) if exts else "        -        "
    if exts:
        row_ext.append((exts[0].get("srtt_ms", 0), exts[0].get("congestion", 1)))
    wl = max([c for c in now[2].values() if c.get("up") and not c.get("iface")], key=lambda c: c.get("srtt_ms", 0), default=None)
    worst = "#%d %.0fms %.2f loss %.1f%%" % (wl["id"], wl.get("srtt_ms", 0), wl.get("congestion", 1), wl.get("loss_pct", 0)) if wl else "-"
    sec = int(now[0] - t0)
    row = dict(sec=sec, total=total, per=per, use=use, cmin=min(congs or [1]), cavg=sum(congs) / len(congs) if congs else 1,
               srtt=sum(srtts) / len(srtts) if srtts else 0, pavg=pa, pmax=pm, lost=lost, cpu=busy, sirq=sirq, nodecpu=nodecpu)
    rows.append(row)
    out("  %3d  %5.0f   " % (sec, total) + "  ".join("%6.0f" % per.get(k, 0) for k in sorted(ports)) +
        "   %3.0f%%  %4.2f/%4.2f   %4.0f  %4.0f/%5.0f  %4d  %4.0f  %5.1f   %5.0f    %s  %s" %
        (use, row["cmin"], row["cavg"], row["srtt"], pa, pm, lost, busy, sirq, nodecpu, extinfo, worst))
    prev = now
for d in dls:
    d.kill()

# 3) summary + diagnosis
if not rows:
    sys.exit()
out("\n[3] summary")
avg = lambda k, rs: sum(r[k] for r in rs) / len(rs)
first, last = rows[:6], rows[-6:]
out("  total: avg %.0f  min %.0f  max %.0f  (nominal %d)" % (avg("total", rows), min(r["total"] for r in rows), max(r["total"] for r in rows), nominal))
out("  first minute avg %.0f  -> last minute avg %.0f" % (avg("total", first), avg("total", last)))
for k in sorted(ports):
    a = sum(r["per"].get(k, 0) for r in rows) / len(rows)
    out("  %-6s avg %5.0f of %4d nominal = %3.0f%%" % (k, a, ports[k][1], 100 * a / ports[k][1] if ports[k][1] else 0))
out("  congestion avg %.2f (1.00 = no queue)  first min %.2f -> last min %.2f" % (avg("cavg", rows), avg("cavg", first), avg("cavg", last)))
out("  ping avg %.0f  max %.0f  lost %d" % (avg("pavg", rows), max(r["pmax"] for r in rows), sum(r["lost"] for r in rows)))
out("  node CPU busy max %.0f%%  softirq max %.1f%%  lf-node max %.0f%% (of one core; %d cores)" %
    (max(r["cpu"] for r in rows), max(r["sirq"] for r in rows), max(r["nodecpu"] for r in rows), ncpu))

if row_ext:
    out("  external line: srtt avg %.0f max %.0f ms; upload-queue factor min %.2f (1.00 = no queue)" %
        (sum(x[0] for x in row_ext) / len(row_ext), max(x[0] for x in row_ext), min(x[1] for x in row_ext)))
try:
    j = subprocess.run(["journalctl", "-u", "lf-node", "--since", "-%ds" % (DUR + 30)], capture_output=True, text=True).stdout
    for l in [l for l in j.splitlines() if "[reorder]" in l or "[adapt]" in l][-6:]:
        out("  log: " + l.split("]: ", 1)[-1])
except Exception:
    pass
out("\n[4] automatic diagnosis")
uses = {k: 100 * sum(r["per"].get(k, 0) for r in rows) / len(rows) / ports[k][1] for k in ports if ports[k][1]}
spread = max(uses.values()) - min(uses.values()) if uses else 0
hints = 0
if max(r["cpu"] for r in rows) > 85 or max(r["nodecpu"] for r in rows) > 85 * ncpu:
    out("  ! node CPU saturated: the VM cannot process more (give it more cores / CPU type host)"); hints += 1
if spread < 8 and avg("total", rows) < 0.9 * nominal:
    out("  ! every port/line runs at the same %% (%.0f-%.0f%%): one GLOBAL limit (VPS shaper or VPS link), not the ports" % (min(uses.values()), max(uses.values()))); hints += 1
if avg("cavg", last) < 0.9:
    out("  ! paths report a queue (congestion %.2f): the shapers lower the speed because of it" % avg("cavg", last)); hints += 1
if avg("total", last) < 0.9 * avg("total", first):
    out("  ! speed falls during the test (%.0f -> %.0f): a feedback loop (delay -> lower limit)" % (avg("total", first), avg("total", last))); hints += 1
for k, u in uses.items():
    if spread >= 8 and u < min(uses.values()) + 3:
        out("  ! port %s is the weakest (%.0f%% of nominal): it is saturated" % (k, u)); hints += 1
if max(r["pmax"] for r in rows) > 500:
    out("  ! ping spikes over 500 ms: stalls are still there"); hints += 1
if not hints:
    out("  no clear limiter on the node: compare with the VPS output")
out("\nfull log: /root/lfdiag-node.txt  -> send it together with the VPS output")
