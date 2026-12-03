#!/usr/bin/env bash
# Open a church tablet (00 = Director, 01-30 = fleet) over the free Projection-PC path.
#   bash android/church-tablet.sh 00
# Why this exists: scrcpy-church.sh picks the FIRST high listening port, but a tablet
# can listen on two (the Director had 41213 = some app, 33761 = adbd, 12/03/2026), and
# the wrong one accepts TCP and never answers adb. Here one tiny relay call also reads
# adbd's own port (`service.adb.tls.port`), then hands IP + PORT to scrcpy-church.sh.
# Never edit C:/dev/SongAlert/tool/scrcpy-church.sh; never scrcpy over the relay bridge.
set -u
NN=$(printf '%02d' "$((10#${1:?usage: church-tablet.sh NN}))")
SA=C:/dev/SongAlert
cd "$SA" || exit 1
export SONGALERT_RELAY_URL=${SONGALERT_RELAY_URL:-https://songalert-relay-5kkhc5nkza-uc.a.run.app}

echo "[$NN] asking the tablet for its Wi-Fi IP and adb port (tiny relay call)..."
TMP=$(mktemp)
printf '%s\n' \
  'shell settings get global adb_wifi_enabled | grep -q 1 || { settings put global adb_wifi_enabled 1; sleep 3; }; ip -4 addr show wlan0 | grep inet; dumpsys wifi | grep -m1 -oE "IP: /[0-9.]+"; echo "TLSPORT=$(getprop service.adb.tls.port)"; ss -ltn | grep LISTEN; true' > "$TMP"
OUT=""
for try in 1 2; do  # the first relay connect after idle often fails (cold start)
  node tool/remote-hands.mjs set "$NN" --hours 1 >/dev/null 2>&1 || { sleep 2; continue; }
  OUT=$(MSYS_NO_PATHCONV=1 node tool/remote-hands.mjs adb "$NN" --file "$(cygpath -w "$TMP")" -- 2>&1)
  node tool/remote-hands.mjs clear "$NN" >/dev/null 2>&1
  echo "$OUT" | grep -q LISTEN && break
  echo "[$NN] relay call failed, trying once more..."; sleep 2
done
rm -f "$TMP"

IP=$(echo "$OUT" | grep -oE '(inet |IP: /)[0-9.]+' | grep -oE '[0-9.]+$' | head -1)
echo "$OUT" | grep -E 'TLSPORT|LISTEN' | tr -s ' ' | sed "s/^/[$NN]   /"
# Candidates: adbd's own port first, then every high wildcard port. Even the property can
# name a dead listener (Director 12/03/2026: property 41213 silent, 33761 answered), so
# knock on each from the Projection PC (free, no relay) and keep the first that answers
# an adb CNXN with STLS/AUTH/CNXN.
CANDS=$( { echo "$OUT" | grep -oE 'TLSPORT=[0-9]+' | cut -d= -f2
           echo "$OUT" | grep LISTEN | grep -vE '127\.0\.0\.1|::1' | grep -oE '(\*|\[::\]|0\.0\.0\.0):[0-9]+' \
             | grep -oE '[0-9]+$' | awk '$1>=30000 && $1<=65535'; } | awk 'NF && !seen[$0]++' | tr '\n' ',' | sed 's/,$//')
PORT=""
if [ -n "$IP" ] && [ -n "$CANDS" ]; then
  echo "[$NN] knocking on ports $CANDS from the Projection PC..."
  PORT=$(ssh -o ConnectTimeout=8 -o BatchMode=yes church-proj "powershell -NoProfile -Command \"\$b=[byte[]](67,78,88,78,1,0,0,1,0,0,4,0,7,0,0,0,50,2,0,0,188,177,167,177,104,111,115,116,58,58,0); foreach(\$p in @($CANDS)){ try { \$c=New-Object Net.Sockets.TcpClient; \$c.Connect('$IP',\$p); \$s=\$c.GetStream(); \$s.ReadTimeout=2500; \$s.Write(\$b,0,\$b.Length); \$r=New-Object byte[] 4; if(\$s.Read(\$r,0,4) -eq 4 -and [Text.Encoding]::ASCII.GetString(\$r) -match 'STLS|AUTH|CNXN'){ \$c.Close(); \$p; break }; \$c.Close() } catch {} }\"" 2>/dev/null | tr -d '\r' | grep -oE '^[0-9]+$' | head -1)
  [ -z "$PORT" ] && echo "[$NN] no port answered like adb; trying the first one anyway"
  PORT=${PORT:-${CANDS%%,*}}
fi
if [ -z "$IP" ] || [ -z "$PORT" ]; then
  echo "Could not read IP/port. Tablet asleep, off church Wi-Fi, or wireless debugging off. Raw:"
  echo "$OUT" | tail -15
  exit 1
fi
exec bash "$SA/tool/scrcpy-church.sh" "$NN" "$IP" "$PORT"
