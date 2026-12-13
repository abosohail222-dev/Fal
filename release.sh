#!/bin/sh
# usage: ./release.sh   -> bumps sw cache version, stamps build time in index.html, writes version.json
set -e
cd "$(dirname "$0")"
N=$(grep -o "falplus-v[0-9]*" sw.js | grep -o "[0-9]*$"); N=$((N+1))
sed -i "s/falplus-v[0-9]*/falplus-v$N/" sw.js
AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sed -i "s/const APPV={v:'[^']*',at:'[^']*'}/const APPV={v:'v$N',at:'$AT'}/" index.html
printf '{"v":"v%s","at":"%s"}\n' "$N" "$AT" > version.json
echo "v$N $AT"
