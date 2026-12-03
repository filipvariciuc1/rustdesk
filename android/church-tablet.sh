#!/usr/bin/env bash
# Open a church tablet (00 = Director, 01-30 = fleet) over the free Projection-PC path.
#   bash android/church-tablet.sh 00
# Why this exists: scrcpy-church.sh picks the FIRST high listening port, but a tablet
# can listen on two (the Director had 41213 = some app, 33761 = adbd, 12/03/2026), and
# the wrong one accepts TCP and never answers adb. Here one tiny relay call also reads
# adbd's own port (`service.adb.tls.port`), then hands IP + PORT to scrcpy-church.sh.
# Never edit C:/dev/SongAlert/tool/scrcpy-church.sh; never scrcpy over the relay bridge.
# After the tunnel is up this does what scrcpy-church.sh does (same tunnel, same
# scrcpy flags), but when scrcpy ends by itself (a drop) it reopens scrcpy on the SAME
# tunnel in about a second, instead of the tab starting the whole ~15 s chain again.
# The last good IP:port is kept, so the next open skips the relay call when it still answers.
set -u
NN=$(printf '%02d' "$((10#${1:?usage: church-tablet.sh NN}))")
# The tab (android_tab.dart) reads this file's last lines when the tablet cannot be reached.
[ -n "${DROID_LOG:-}" ] && exec >"$DROID_LOG" 2>&1
SA=C:/dev/SongAlert
cd "$SA" || exit 1
export SONGALERT_RELAY_URL=${SONGALERT_RELAY_URL:-https://songalert-relay-5kkhc5nkza-uc.a.run.app}
LOCAL=$((15500 + 10#$NN))
SERIAL=127.0.0.1:$LOCAL
TITLE="Tablet $NN - free via Projection"
CACHE="$(cygpath -u "${TEMP:-/tmp}" 2>/dev/null || echo /tmp)/rd-church-$NN.addr"

# knock IP PORTS: prints the first port that answers an adb CNXN, from the Projection PC.
knock() {
  ssh -o ConnectTimeout=8 -o BatchMode=yes church-proj "powershell -NoProfile -Command \"\$b=[byte[]](67,78,88,78,1,0,0,1,0,0,4,0,7,0,0,0,50,2,0,0,188,177,167,177,104,111,115,116,58,58,0); foreach(\$p in @($2)){ try { \$c=New-Object Net.Sockets.TcpClient; \$c.Connect('$1',\$p); \$s=\$c.GetStream(); \$s.ReadTimeout=2500; \$s.Write(\$b,0,\$b.Length); \$r=New-Object byte[] 4; if(\$s.Read(\$r,0,4) -eq 4 -and [Text.Encoding]::ASCII.GetString(\$r) -match 'STLS|AUTH|CNXN'){ \$c.Close(); \$p; break }; \$c.Close() } catch {} }\"" 2>/dev/null | tr -d '\r' | grep -oE '^[0-9]+$' | head -1
}

IP=""; PORT=""
if [ -s "$CACHE" ]; then
  read -r CIP CPORT < "$CACHE"
  if [ -n "${CIP:-}" ] && [ -n "${CPORT:-}" ]; then
    echo "[$NN] trying the last address $CIP:$CPORT (no relay call)..."
    [ -n "$(knock "$CIP" "$CPORT")" ] && { IP=$CIP; PORT=$CPORT; }
  fi
fi
if [ -z "$PORT" ]; then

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
  PORT=$(knock "$IP" "$CANDS")
  [ -z "$PORT" ] && echo "[$NN] no port answered like adb; trying the first one anyway"
  PORT=${PORT:-${CANDS%%,*}}
fi
if [ -z "$IP" ] || [ -z "$PORT" ]; then
  echo "Could not read IP/port. Tablet asleep, off church Wi-Fi, or wireless debugging off. Raw:"
  echo "$OUT" | tail -15
  exit 1
fi
fi  # end of the relay lookup
echo "$IP $PORT" > "$CACHE"
echo "[$NN] tablet at $IP:$PORT -> local $SERIAL via church-proj"

ssh -o ExitOnForwardFailure=yes -o ServerAliveInterval=20 -N -L "$LOCAL:$IP:$PORT" church-proj &
SSHPID=$!
cleanup() { adb disconnect "$SERIAL" >/dev/null 2>&1; kill "$SSHPID" 2>/dev/null; }
trap cleanup EXIT INT TERM

# adb on the tunnel; true when the tablet answers as "device".
attach() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$SSHPID" 2>/dev/null || { echo "ssh tunnel died (port $LOCAL busy, or Projection off)"; return 1; }
    [ "$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d '\r')" = device ] && return 0
    adb connect "$SERIAL" >/dev/null 2>&1
    sleep 1
  done
  echo "adb could not connect to $SERIAL ($(adb devices | tr -d '\r' | grep "$SERIAL"))"
  return 1
}
sleep 1
attach || exit 1
echo "[$NN] model $(adb -s "$SERIAL" shell getprop ro.product.model | tr -d '\r'). Opening scrcpy."

# scrcpy ships its own, different adb; that one would restart the shared adb server
# and drop the relay forwards. Hand it the adb on PATH instead (as droid-open.sh does).
adb_path=$(command -v adb)
ADB=$(cygpath -w "$adb_path" 2>/dev/null || echo "$adb_path")
export ADB

# Exit 0 = its window was closed (the tab closed): done. Anything else is a drop: the
# tablet's encoder stops when the lock screen goes away, Wi-Fi blips. Reopen at once on
# the same tunnel; 5 quick drops in a row = give up and let the tab say so.
quick=0
while :; do
  started=$(date +%s)
  scrcpy -s "$SERIAL" --max-size 1024 --video-bit-rate 2M --window-title "$TITLE"
  rc=$?
  [ "$rc" -eq 0 ] && exit 0
  echo "[$NN] scrcpy ended by itself (exit $rc) at $(date +%H:%M:%S); reopening on the same tunnel"
  [ $(( $(date +%s) - started )) -lt 10 ] && quick=$((quick + 1)) || quick=0
  [ "$quick" -ge 5 ] && { echo "$NN keeps dropping. Check its Wi-Fi."; exit 1; }
  attach || exit 1
done
