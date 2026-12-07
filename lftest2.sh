#!/bin/bash
# like lftest.sh, plus: every second, the 3 paths with the highest delay
DUR=${1:-60}; LINE=${2:-11212}
URL=https://fsn1-speed.hetzner.com/10GB.bin
CFG=/etc/linkfuse/node.json
TOKEN=$(python3 -c "import json;print(json.load(open('$CFG'))['api_token'])")
PORT=$(python3 -c "import json;print(json.load(open('$CFG')).get('api_listen',':8088').split(':')[-1])")
nsrx() { ip netns exec lfcard-$1 sh -c 'for f in /sys/class/net/*/statistics/rx_bytes; do case $f in */lo/*) ;; *) cat $f;; esac; done' 2>/dev/null | awk '{s+=$1} END {print s+0}'; }
worst() { curl -s -m 1 -H "Authorization: Bearer $TOKEN" http://127.0.0.1:$PORT/api/stats | python3 -c "
import json,sys
try: c=json.load(sys.stdin)['cards']
except Exception: print('-'); sys.exit()
c=sorted([x for x in c if x.get('up')],key=lambda x:-x.get('srtt_ms',0))[:3]
print(' '.join('#%d:%dms'%(x['id'],x['srtt_ms']) for x in c))"; }
START=$(date '+%Y-%m-%d %H:%M:%S')
for i in $(seq 8); do curl -s --interface lf0 -o /dev/null --max-time $DUR $URL & done
ping -i 0.5 -w $DUR 10.9.0.1 > /tmp/lfping.txt 2>&1 &
p=$(cat /sys/class/net/lf0/statistics/rx_bytes); pl=$(nsrx $LINE)
echo "sec  total  external  slowest paths (delay)"
for s in $(seq $DUR); do
  sleep 1
  c=$(cat /sys/class/net/lf0/statistics/rx_bytes); cl=$(nsrx $LINE)
  printf "%3d  %5d  %8d  %s\n" $s $(( (c-p)*8/1000000 )) $(( (cl-pl)*8/1000000 )) "$(worst)"
  p=$c; pl=$cl
done | tee /tmp/lftest.txt
wait 2>/dev/null
echo "----- summary -----"
awk 'NR>5 {n++; s+=$2; ss+=$2*$2; e+=$3; if(min==""||$2<min)min=$2; if($2>max)max=$2}
  END {a=s/n; sd=sqrt(ss/n-a*a); printf "total Mbps (after 5 s): min %d  avg %.0f  max %d  swing (stdev) %.0f\nexternal line avg %.0f Mbps\n", min, a, max, sd, e/n}' /tmp/lftest.txt
awk -v m="$(awk 'NR>5 && $2>x {x=$2} END {print x}' /tmp/lftest.txt)" 'NR>5 && $2 < 0.6*m {d++} END {printf "seconds below 60%% of max: %d\n", d+0}' /tmp/lftest.txt
echo "paths most often among the slowest (>300 ms):"
grep -oE "#[0-9]+:[0-9]+ms" /tmp/lftest.txt | awk -F'[#:m]' '$3>300 {print "#"$2}' | sort | uniq -c | sort -rn | head -6
echo "ping:"; tail -2 /tmp/lfping.txt
echo "reorder (download):"; journalctl -u lf-node --since "$START" | grep -o "\[reorder\].*" | tail -3
echo "ports:"; journalctl -u lf-node --since "10 min ago" | grep -o "\[ports\].*" | tail -2
