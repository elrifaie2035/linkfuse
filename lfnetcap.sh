#!/bin/bash
# Internet capacity of the cards DIRECTLY from the provider (no tunnel, no
# VPS): every running card/subscription downloads from the internet at the
# same time for N seconds, and the speeds are added up.
#   sudo bash lfnetcap.sh all [seconds, default 30]
#   sudo bash lfnetcap.sh ens19
#   sudo bash lfnetcap.sh vmbr3
# The provider puts all hotspot cards behind one public address, and a single
# speed server refuses dozens of downloads from one address (that gave 0
# before), so the cards are spread over several public speed servers.
# Run it at a quiet moment: it fills the provider ports for N seconds.
PORT=${1:-all}; DUR=${2:-30}
SOURCES="
https://speed.cloudflare.com/__down?bytes=2000000000
https://fsn1-speed.hetzner.com/10GB.bin
https://nbg1-speed.hetzner.com/10GB.bin
https://hel1-speed.hetzner.com/10GB.bin
https://proof.ovh.net/files/10Gb.dat
http://speedtest.tele2.net/10GB.zip
https://mirror.leaseweb.com/speedtest/10000mb.bin
https://ash-speed.hetzner.com/10GB.bin
"
CFG=/etc/linkfuse/node.json
TOKEN=$(python3 -c "import json;print(json.load(open('$CFG'))['api_token'])")
API=http://127.0.0.1:$(python3 -c "import json;print(json.load(open('$CFG')).get('api_listen',':8088').split(':')[-1])")

# Names are resolved here: inside a card's namespace there may be no DNS.
declare -a URLS RES
for u in $SOURCES; do
  host=$(echo "$u" | awk -F/ '{print $3}')
  ip=$(getent ahostsv4 "$host" | awk 'NR==1{print $1}')
  [ -n "$ip" ] || { echo "skip $host (no DNS)"; continue; }
  case "$u" in https*) p=443;; *) p=80;; esac
  URLS+=("$u"); RES+=("$host:$p:$ip")
done
[ ${#URLS[@]} -gt 0 ] || { echo "no source resolved"; exit 1; }

LIST=$(curl -s -H "Authorization: Bearer $TOKEN" $API/api/stats | python3 -c "
import json,sys
for c in json.load(sys.stdin)['cards']:
    if c.get('up') and not c.get('iface') and ('$PORT'=='all' or c.get('entry')=='$PORT'):
        print(c['id'], c.get('base_kbps',0), c.get('entry') or '?')")
[ -n "$LIST" ] || { echo "no running paths on $PORT"; exit 1; }
D=$(mktemp -d)
NOM=0; N=0; i=0
while read id kbps ent; do
  k=$((i % ${#URLS[@]})); i=$((i+1))
  echo "$ent ${URLS[$k]}" > $D/$id.meta
  NOM=$((NOM+kbps)); N=$((N+1))
  ip netns exec lfcard-$id curl -s -o /dev/null --max-time $DUR --resolve "${RES[$k]}" \
     -w "%{speed_download}" "${URLS[$k]}" > $D/$id 2>/dev/null &
done <<< "$LIST"
echo "$PORT: $N paths, $((NOM/1000)) Mbps on paper - downloading from the internet on all of them for $DUR s ..."
wait
python3 - "$D" <<'EOF'
import os,sys
d=sys.argv[1]; r=[]; per={}; src={}
for f in os.listdir(d):
    if f.endswith('.meta'): continue
    try: v=float(open(os.path.join(d,f)).read() or 0)*8/1e6
    except Exception: v=0.0
    ent,url=open(os.path.join(d,f+'.meta')).read().split()
    r.append((v,f)); per[ent]=per.get(ent,0)+v
    s=src.setdefault(url.split('/')[2],[0,0,0.0]); s[0]+=1; s[1]+= v>0.5; s[2]+=v
print("per source (cards / working / Mbps):")
for k,(n,ok,v) in sorted(src.items()): print("  %-28s %3d / %3d  %6.0f" % (k,n,ok,v))
for k in sorted(per): print("  port %-8s %.0f Mbps" % (k, per[k]))
tot=sum(x for x,_ in r)
print("total real from the internet: %.0f Mbps" % tot)
r.sort()
print("slowest: " + "  ".join("#%s %.2f" % (f,x) for x,f in r[:6]))
print("fastest: " + "  ".join("#%s %.2f" % (f,x) for x,f in r[-3:]))
EOF
rm -rf $D
