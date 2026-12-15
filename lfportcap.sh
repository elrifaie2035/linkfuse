#!/bin/bash
# Real capacity of a provider port, measured OUTSIDE the tunnel: every running
# card/line of the port downloads at the same time for N seconds.
#   sudo bash lfportcap.sh vmbr3 [seconds, default 20]
#   sudo bash lfportcap.sh ens19
#   sudo bash lfportcap.sh all            -> every port at the same time
# Run it when the network is quiet (it fills the port for N seconds).
PORT=${1:?port name, e.g. vmbr3, or all}; DUR=${2:-20}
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
    if c.get('up') and not c.get('iface') and ('$PORT'=='all' or c.get('entry')=='$PORT'):
        print(c['id'], c.get('base_kbps',0), c.get('entry') or '?')")
[ -n "$LIST" ] || { echo "no running paths on $PORT"; exit 1; }
D=$(mktemp -d)
NOM=0; N=0
while read id kbps ent; do
  echo $ent > $D/$id.port
  NOM=$((NOM+kbps)); N=$((N+1))
  ip netns exec lfcard-$id curl -s -o /dev/null --max-time $DUR -w "%{speed_download}" $URL > $D/$id 2>/dev/null &
done <<< "$LIST"
echo "$PORT: $N paths, $((NOM/1000)) Mbps on paper - downloading on all of them for $DUR s ..."
# tunnel traffic (the users) on the same cards during the test
curl -s -H "Authorization: Bearer $TOKEN" $API/api/stats > $D/stats1.json; T1=$(date +%s.%N)
wait
curl -s -H "Authorization: Bearer $TOKEN" $API/api/stats > $D/stats2.json; T2=$(date +%s.%N)
echo "$T1 $T2" > $D/times.txt
python3 - "$D" <<'EOF'
import os,sys
d=sys.argv[1]; r=[]
per={}
import json
t1,t2=map(float,open(os.path.join(d,'times.txt')).read().split())
a={c['id']:c for c in json.load(open(os.path.join(d,'stats1.json')))['cards']}
b={c['id']:c for c in json.load(open(os.path.join(d,'stats2.json')))['cards']}
tun=sum((b[i]['rx_bytes']-a[i]['rx_bytes']) for i in b if i in a and not b[i].get('iface'))*8/(t2-t1)/1e6
for f in os.listdir(d):
    if f.endswith('.port') or f.endswith('.json') or f.endswith('.txt'): continue
    try: v=float(open(os.path.join(d,f)).read() or 0)*8/1e6
    except Exception: v=0.0
    r.append((v,f))
    pt=open(os.path.join(d,f+'.port')).read().strip()
    per[pt]=per.get(pt,0)+v
tot=sum(x for x,_ in r)
for k in sorted(per): print("  %-8s %.0f Mbps" % (k, per[k]))
print("test (outside the tunnel): %.0f Mbps" % tot)
print("users through the tunnel on the same cards at the same time: %.0f Mbps" % tun)
print("=> the cards carried in total: %.0f Mbps" % (tot+tun))
r.sort()
print("slowest: " + "  ".join("#%s %.2f" % (f,x) for x,f in r[:6]))
print("fastest: " + "  ".join("#%s %.2f" % (f,x) for x,f in r[-3:]))
EOF
rm -rf $D
