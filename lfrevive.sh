#!/bin/bash
# Return the "expired" stock cards to "ready" so the node tries them again.
# Cards that really ended fail at login and go to "rejected" by themselves.
#   sudo bash lfrevive.sh        -> show only (changes nothing)
#   sudo bash lfrevive.sh go     -> backup, stop lf-node, change, start lf-node
#                                    (run "go" with systemd-run when SSH goes through the tunnel)
F=/etc/linkfuse/stock.json
COUNT=$(python3 -c 'import json;print(sum(1 for c in json.load(open("'$F'"))["cards"] if c.get("status")=="expired"))')
echo "expired cards in stock: $COUNT"
if [ "$1" != "go" ]; then
  python3 -c 'import json
for c in json.load(open("'$F'"))["cards"]:
    if c.get("status")=="expired": print(c["id"], c.get("username"), "ended", c.get("ended_at","")[:16], c.get("last_error",""))'
  echo "nothing changed. to apply: sudo bash $0 go"
  exit 0
fi
[ "$COUNT" = "0" ] && { echo "nothing to do"; exit 0; }
cp "$F" "$F.bak-$(date +%m%d-%H%M)"
systemctl stop lf-node
python3 - "$F" <<'EOF'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
n = 0
for c in d["cards"]:
    if c.get("status") == "expired":
        c["status"] = "unused"
        for k in ("first_login", "expires_at", "ended_at", "last_error", "last_fail_at"):
            c.pop(k, None)
        c["fails"] = 0
        n += 1
json.dump(d, open(p, "w"), ensure_ascii=False, indent=2)
print("returned to ready:", n)
EOF
chmod 600 "$F"
systemctl start lf-node
echo "lf-node started"
