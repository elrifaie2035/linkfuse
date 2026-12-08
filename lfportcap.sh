#!/bin/bash
# Real capacity of a provider port, measured OUTSIDE the tunnel: every running
# card/line of the port downloads at the same time for N seconds.
#   sudo bash lfportcap.sh vmbr3 [seconds, default 20]
#   sudo bash lfportcap.sh ens19
# Run it when the network is quiet (it fills the port for N seconds).
PORT=${1:?port name, e.g. vmbr3}; DUR=${2:-20}
# Source = our own VPS (lfsrc.py running there): a public speed server limits
# parallel downloads per address, and the provider puts all hotspot cards
# behind the same public address, so they got 0 there.
URL=${URL:-http://140.82.39.22:8099/}
CFG=/etc/linkfuse/node.json
TOKEN=$(python3 -c "import json;print(json.load(open('$CFG'))['api_token'])")
API=http://127.0.0.1:$(python3 -c "import json;print(json.load(open('$CFG')).get('api_listen',':8088').split(':')[-1])")
LIST=$(curl -s -H "Authorization: Bearer $TOKEN" $API/api/stats | python3 -c "
import json,sys
for c in json.load(sys.stdin)['cards']:
    if c.get('up') and c.get('entry')=='$PORT' and not c.get('iface'):
        print(c['id'], c.get('base_kbps',0))")
[ -n "$LIST" ] || { echo "no running paths on $PORT"; exit 1; }
D=$(mktemp -d)
NOM=0; N=0
while read id kbps; do
  NOM=$((NOM+kbps)); N=$((N+1))
  ip netns exec lfcard-$id curl -s -o /dev/null --max-time $DUR -w "%{speed_download}" $URL > $D/$id 2>/dev/null &
done <<< "$LIST"
echo "$PORT: $N paths, $((NOM/1000)) Mbps on paper - downloading on all of them for $DUR s ..."
wait
python3 - "$D" <<'EOF'
import os,sys
d=sys.argv[1]; r=[]
for f in os.listdir(d):
    try: r.append((float(open(os.path.join(d,f)).read() or 0)*8/1e6, f))
    except Exception: r.append((0.0,f))
tot=sum(x for x,_ in r)
print("total real: %.0f Mbps" % tot)
r.sort()
print("slowest: " + "  ".join("#%s %.2f" % (f,x) for x,f in r[:6]))
print("fastest: " + "  ".join("#%s %.2f" % (f,x) for x,f in r[-3:]))
EOF
rm -rf $D
