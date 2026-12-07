#!/bin/bash
# Per-port load test: how much each port really delivers vs. its nominal capacity.
# Usage (on the node): sudo bash /usr/local/bin/lfports.sh [seconds, default 40]
DUR=${1:-40}
URL=https://fsn1-speed.hetzner.com/10GB.bin
CFG=/etc/linkfuse/node.json
TOKEN=$(python3 -c "import json;print(json.load(open('$CFG'))['api_token'])")
PORT=$(python3 -c "import json;print(json.load(open('$CFG')).get('api_listen',':8088').split(':')[-1])")
snap() { curl -s -m 3 -H "Authorization: Bearer $TOKEN" http://127.0.0.1:$PORT/api/stats; }

echo "external line / lines state:"
snap | python3 -c "
import json,sys
for c in json.load(sys.stdin)['cards']:
    if c.get('iface') or c.get('kind') in ('dhcp','pppoe'):
        print('  #%d %s kind=%s state=%s phase=%s base=%d tier=%d %s'%(c['id'],c.get('iface') or c.get('entry',''),c.get('kind',''),c.get('state'),c.get('phase',''),c.get('base_kbps',0)//1000,c.get('tier',0),(c.get('last_error') or '')[:60]))"
echo "port caps (max_kbps):"
curl -s -m 3 -H "Authorization: Bearer $TOKEN" http://127.0.0.1:$PORT/api/entries | python3 -c "
import json,sys
d=json.load(sys.stdin); d=d.get('entries',d) if isinstance(d,dict) else d
for e in d: print('  %s (%s): max %s Mbps'%(e.get('name'),e.get('iface'),(e.get('max_kbps') or 0)//1000 or 'none'))"

for i in $(seq 8); do curl -s --interface lf0 -o /dev/null --max-time $((DUR+5)) $URL & done
echo "downloading $DUR s ..."
sleep 8
snap > /tmp/lfp1.json; t1=$(date +%s.%N)
sleep $((DUR-10))
snap > /tmp/lfp2.json; t2=$(date +%s.%N)
wait 2>/dev/null
python3 - "$t1" "$t2" <<'EOF'
import json,sys
t1,t2=float(sys.argv[1]),float(sys.argv[2]); dt=t2-t1
a={c['id']:c for c in json.load(open('/tmp/lfp1.json'))['cards']}
b=json.load(open('/tmp/lfp2.json'))['cards']
ports={}
for c in b:
    if not c.get('up') or c['id'] not in a: continue
    name=c.get('iface') and ('line '+c['iface']) or c.get('entry') or '?'
    p=ports.setdefault(name,[0,0,0.0,[]])
    mb=(c['rx_bytes']-a[c['id']]['rx_bytes'])*8/dt/1e6
    p[0]+=1; p[1]+=c.get('base_kbps',0)/1000; p[2]+=mb
    p[3].append((mb,c['id'],c.get('base_kbps',0)/1000))
print('%-14s %6s %9s %9s %6s'%('port','paths','nominal','real','use%'))
T=[0,0,0]
for n,(k,nom,real,lst) in sorted(ports.items()):
    print('%-14s %6d %9.0f %9.0f %5.0f%%'%(n,k,nom,real,100*real/nom if nom else 0))
    T[0]+=k;T[1]+=nom;T[2]+=real
print('%-14s %6d %9.0f %9.0f %5.0f%%'%('TOTAL',T[0],T[1],T[2],100*T[2]/T[1] if T[1] else 0))
print('\nweakest cards (real Mbps vs nominal):')
allc=sorted([x+(n,) for n,v in ports.items() for x in v[3] if x[2]<=3],key=lambda x:x[0])[:8]
for mb,i,nom,n in allc: print('  #%d %s: %.2f of %.0f'%(i,n,mb,nom))
EOF
