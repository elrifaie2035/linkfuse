#!/bin/bash
# Set the capacity on paper (base_kbps) of every broadband PPPoE line, live.
# usage: sudo bash lfpppoe-base.sh 8800      (show only: sudo bash lfpppoe-base.sh)
set -e
CFG=/etc/linkfuse/node.json
TOKEN=$(python3 -c 'import json;print(json.load(open("'$CFG'")).get("api_token",""))')
LISTEN=$(python3 -c 'import json;print(json.load(open("'$CFG'")).get("api_listen",":8088"))')
API="http://127.0.0.1:${LISTEN##*:}"
H="Authorization: Bearer $TOKEN"
NEW="$1"
if [ -n "$NEW" ] && ! [[ "$NEW" =~ ^[0-9]+$ && "$NEW" -ge 4000 && "$NEW" -le 12000 ]]; then
  echo "value must be a number 4000-12000 (kbps)"; exit 1
fi
IDS=$(curl -s -H "$H" "$API/api/cards" | python3 -c '
import json,sys
for c in json.load(sys.stdin):
    if c.get("kind")=="pppoe": print(c["id"], c.get("base_kbps"))')
[ -z "$IDS" ] && { echo "no broadband lines found (or wrong token)"; exit 1; }
echo "$IDS" | while read -r id kb; do
  if [ -n "$NEW" ]; then
    r=$(curl -s -H "$H" -X PATCH -d "{\"base_kbps\":$NEW}" "$API/api/cards/$id")
    case "$r" in *error*) echo "line $id: $r";; *) echo "line $id: $kb -> $NEW";; esac
  else
    echo "line $id: $kb"
  fi
done
