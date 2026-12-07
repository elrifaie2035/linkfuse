#!/bin/bash
# Move running hotspot cards from one port to another, one card at a time
# (each card is logged out there and logged in on the new port: ~10 s gap for
# that card only; the bond keeps running on the others).
#   sudo bash lfmove.sh vmbr3 ens19 1     -> move ONE card (test first)
#   sudo bash lfmove.sh vmbr3 ens19       -> move all hotspot cards of vmbr3
#   sudo bash lfmove.sh undo              -> put every moved card back where it was
# PPPoE / external lines are never moved (their accounts belong to their own port).
CFG=/etc/linkfuse/node.json
LOG=/etc/linkfuse/moved-cards.txt
TOKEN=$(python3 -c "import json;print(json.load(open('$CFG'))['api_token'])")
API=http://127.0.0.1:$(python3 -c "import json;print(json.load(open('$CFG')).get('api_listen',':8088').split(':')[-1])")
H="Authorization: Bearer $TOKEN"
patch() { curl -s -m 60 -X PATCH -H "$H" -H "Content-Type: application/json" --data "{\"entry\":\"$2\"}" $API/api/cards/$1; echo; }

if [ "$1" = "undo" ]; then
  [ -s $LOG ] || { echo "nothing to undo"; exit 0; }
  tac $LOG | while read id old; do
    [ "$old" = "-" ] && old=""
    echo "#$id -> ${old:-automatic}"; patch $id "$old"; sleep 3
  done
  mv $LOG $LOG.done-$(date +%s); exit 0
fi

FROM=$1; TO=$2; N=${3:-100000}
[ -n "$FROM" ] && [ -n "$TO" ] || { echo "usage: lfmove.sh FROM TO [count] | undo"; exit 1; }
IDS=$(curl -s -H "$H" $API/api/stats | python3 -c "
import json,sys
for c in json.load(sys.stdin)['cards']:
    if c.get('up') and c.get('entry')=='$FROM' and not c.get('iface') and c.get('kind','hotspot') in ('','hotspot'):
        print(c['id'], c.get('pinned_entry') or '-')" | head -n $N)
[ -n "$IDS" ] || { echo "no running hotspot cards on $FROM"; exit 0; }
echo "$IDS" | wc -l | xargs echo "cards to move:"
echo "$IDS" | while read id old; do
  echo "$id $old" >> $LOG
  echo -n "#$id $FROM -> $TO: "; patch $id "$TO"
  sleep 3
done
sleep 20
echo "now running per port:"
curl -s -H "$H" $API/api/stats | python3 -c "import json,sys,collections;c=json.load(sys.stdin)['cards'];print(collections.Counter(x.get('entry','?') for x in c if x.get('up')))"
