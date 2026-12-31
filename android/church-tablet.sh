#!/usr/bin/env bash
# Open a church tablet (00 = Director, 01-30 = fleet) through the first church PC that is on (see HOPS).
#   bash android/church-tablet.sh 00
# Why this exists: scrcpy-church.sh picks the FIRST high listening port, but a tablet
# can listen on two (the Director had 41213 = some app, 33761 = adbd, 12/03/2026), and
# the wrong one accepts TCP and never answers adb. Here one tiny relay call also reads
# adbd's own port (`service.adb.tls.port`), then knocks on each candidate.
# Never edit C:/dev/SongAlert/tool/scrcpy-church.sh; never scrcpy over the relay bridge.
# After the tunnel is up this does what scrcpy-church.sh does (same scrcpy flags), but
# when scrcpy ends by itself (a drop) it reopens scrcpy on the same tunnel in about a
# second. When the tablet's adb moved to a new port (the Director does on every unlock,
# 12/03/2026: 41591 -> 33105), it looks the port up again and opens a new tunnel itself,
# so the tab never starts the whole chain again.
# The last good IP:port is kept, so the next open skips the relay call when it still answers.
# The tablet's serial number is kept with it: the router can give that address to another tablet,
# and then the card must not open the wrong one. The relay knows the tablet by its number, so
# the serial it reports is the right one.
# After a drop ONE ssh call (church-mdns.ps1) knocks on the old port and, if adb left it,
# asks the tablet itself over mDNS for the new one, waiting up to 7 s for adbd to come back.
# Only when that fails does it make the relay call (~17 s). The Director never answers mDNS
# (12/03/2026): the first time the relay finds it where mDNS heard nothing, a marker file
# (rd-church-NN.nomdns, 7 days) makes it skip mDNS and wake the relay at drop time instead.
set -u
NN=$(printf '%02d' "$((10#${1:?usage: church-tablet.sh NN}))")
# The tab (android_tab.dart) reads this file's last lines when the tablet cannot be reached.
[ -n "${DROID_LOG:-}" ] && exec >"$DROID_LOG" 2>&1
HERE=$(cd "$(dirname "$0")" && pwd)   # before the cd below
SA=C:/dev/SongAlert
cd "$SA" || exit 1
export SONGALERT_RELAY_URL=${SONGALERT_RELAY_URL:-https://songalert-relay-5kkhc5nkza-uc.a.run.app}
LOCAL=$((15500 + 10#$NN))
SERIAL=127.0.0.1:$LOCAL
TITLE="Tablet $NN - free via Projection"   # must equal "title" in church-android.json: never change it, whatever PC is the hop
CACHE="$(cygpath -u "${TEMP:-/tmp}" 2>/dev/null || echo /tmp)/rd-church-$NN.addr"
NOMDNS="${CACHE%.addr}.nomdns"   # this tablet never answers mDNS (the Director)
MISS="${CACHE%.addr}.mdnsmiss"   # IP that heard no mDNS reply at all, until the relay confirms it
SSHPID=""
SNO=""     # serial number of this card's tablet
WRONG=""   # set when another tablet answered at its address
# HOP: the church PC every ssh below goes through, the first of these that answers (Filip
# 12/17/2026: Projection was off, NUC and Transmisie on, the tab hung). All three sit on the
# church Wi-Fi LAN and run PowerShell. Transmisie (church-stream) is left out on purpose: it
# is only reachable through the NUC (ProxyJump), so it never helps when the NUC is off.
# Translation (church-trans) is untested as a hop (it was off when this was written).
HOPS="church-proj church-nuc church-trans"
pick_hop() {
  local h
  for h in $HOPS; do
    timeout 6 ssh -o ConnectTimeout=3 -o BatchMode=yes "$h" exit >/dev/null 2>&1 && { echo "$h"; return 0; }
  done
  return 1
}
ts() { date +%H:%M:%S.%3N; }
# warm: wake the relay (Cloud Run) now, so the real call a few seconds later misses the cold
# start that made the first try fail (12/03/2026: 6.3 s, then "non-101").
warm() { curl -s -o /dev/null --max-time 15 "$SONGALERT_RELAY_URL" >/dev/null 2>&1 & }

# knock IP PORTS: prints the first port that answers an adb CNXN, from the hop PC.
# Sent as -EncodedCommand: the NUC's ssh shell expands $ itself, so a plain -Command lost
# every variable there and no port ever answered (12/17/2026, Director via church-nuc).
knock() {
  local enc
  enc=$(printf '%s' "\$b=[byte[]](67,78,88,78,1,0,0,1,0,0,4,0,7,0,0,0,50,2,0,0,188,177,167,177,104,111,115,116,58,58,0); foreach(\$p in @($2)){ try { \$c=New-Object Net.Sockets.TcpClient; \$c.Connect('$1',\$p); \$s=\$c.GetStream(); \$s.ReadTimeout=2500; \$s.Write(\$b,0,\$b.Length); \$r=New-Object byte[] 4; if(\$s.Read(\$r,0,4) -eq 4 -and [Text.Encoding]::ASCII.GetString(\$r) -match 'STLS|AUTH|CNXN'){ \$c.Close(); \$p; break }; \$c.Close() } catch {} }" \
    | iconv -f utf-8 -t utf-16le | base64 -w0)
  ssh -o ConnectTimeout=8 -o BatchMode=yes "$HOP" "powershell -NoProfile -NonInteractive -EncodedCommand $enc" 2>/dev/null | tr -d '\r' | grep -oE '^[0-9]+$' | head -1
}

# find_port IP OLD MS: one ssh call to the hop PC. Prints OLD when adb still answers
# there, else the port the tablet names over mDNS within MS ms (only once adb answers on it),
# else nothing. A tablet with the .nomdns marker only gets the knock on OLD.
find_port() {
  local enc out
  if [ -n "$(find "$NOMDNS" -mtime -7 2>/dev/null)" ]; then
    [ "${2:-0}" -gt 0 ] && knock "$1" "$2"
    return 0
  fi
  enc=$(sed -e "s/__IP__/$1/" -e "s/__OLD__/${2:-0}/" -e "s/__MS__/${3:-3000}/" "$HERE/church-mdns.ps1" \
    | iconv -f utf-8 -t utf-16le | base64 -w0)
  out=$(ssh -o ConnectTimeout=8 -o BatchMode=yes "$HOP" "powershell -NoProfile -NonInteractive -EncodedCommand $enc" 2>/dev/null | tr -d '\r')
  if echo "$out" | grep -q 'heard=0 '; then echo "$1" > "$MISS"; else rm -f "$MISS"; fi
  echo "$out" | grep -oE '^port [0-9]+' | cut -d' ' -f2 | head -1
}

# lookup: sets IP and PORT (cached address, then mDNS, else one tiny relay call), or exits.
lookup() {
  IP=""; PORT=""; WRONG=""
  if [ -s "$CACHE" ]; then
    read -r CIP CPORT CSNO < "$CACHE"
    # A file without a serial is from before 12/31/2026: ask the relay once.
    if [ -n "${CIP:-}" ] && [ -n "${CPORT:-}" ] && [ -n "${CSNO:-}" ]; then
      echo "[$NN] trying the last address $CIP:$CPORT, then mDNS (no relay call)..."
      [ -f "$NOMDNS" ] && warm
      P=$(find_port "$CIP" "$CPORT" 3000)
      [ -n "$P" ] && { IP=$CIP; PORT=$P; SNO=$CSNO; echo "[$NN] adb answers on $PORT at $(ts)"; return 0; }
    fi
  fi

  echo "[$NN] asking the tablet for its Wi-Fi IP and adb port (tiny relay call)..."
  local TMPF OUT CANDS   # not TMP: that is the Windows temp env var, and adb (started by node) would inherit it and fail to start
  TMPF=$(mktemp)
  printf '%s\n' \
    'shell settings get global adb_wifi_enabled | grep -q 1 || { settings put global adb_wifi_enabled 1; sleep 3; }; ip -4 addr show wlan0 | grep inet; dumpsys wifi | grep -m1 -oE "IP: /[0-9.]+"; echo "TLSPORT=$(getprop service.adb.tls.port)"; echo "SNO=$(getprop ro.serialno)"; ss -ltn | grep LISTEN; true' > "$TMPF"
  OUT=""
  for try in 1 2; do  # the first relay connect after idle often fails (cold start)
    node tool/remote-hands.mjs set "$NN" --hours 1 >/dev/null 2>&1 || { sleep 2; continue; }
    OUT=$(MSYS_NO_PATHCONV=1 node tool/remote-hands.mjs adb "$NN" --file "$(cygpath -w "$TMPF")" -- 2>&1)
    node tool/remote-hands.mjs clear "$NN" >/dev/null 2>&1
    echo "$OUT" | grep -q LISTEN && break
    echo "[$NN] relay call failed, trying once more..."; sleep 2
  done
  rm -f "$TMPF"

  IP=$(echo "$OUT" | grep -oE '(inet |IP: /)[0-9.]+' | grep -oE '[0-9.]+$' | head -1)
  SNO=$(echo "$OUT" | tr -d '\r' | grep -oE '^SNO=[A-Za-z0-9._-]+' | cut -d= -f2 | head -1)
  echo "$OUT" | grep -E 'TLSPORT|LISTEN' | tr -s ' ' | sed "s/^/[$NN]   /"
  # Candidates: adbd's own port first, then every high wildcard port. Even the property can
  # name a dead listener (Director 12/03/2026: property 41213 silent, 33761 answered), so
  # knock on each from the hop PC (free, no relay) and keep the first that answers
  # an adb CNXN with STLS/AUTH/CNXN.
  CANDS=$( { echo "$OUT" | grep -oE 'TLSPORT=[0-9]+' | cut -d= -f2
             echo "$OUT" | grep LISTEN | grep -vE '127\.0\.0\.1|::1' | grep -oE '(\*|\[::\]|0\.0\.0\.0):[0-9]+' \
               | grep -oE '[0-9]+$' | awk '$1>=30000 && $1<=65535'; } | awk 'NF && !seen[$0]++' | tr '\n' ',' | sed 's/,$//')
  if [ -n "$IP" ] && [ -n "$CANDS" ]; then
    echo "[$NN] knocking on ports $CANDS from $HOP..."
    PORT=$(knock "$IP" "$CANDS")
    [ -z "$PORT" ] && echo "[$NN] no port answered like adb; trying the first one anyway"
    PORT=${PORT:-${CANDS%%,*}}
  fi
  if [ -z "$IP" ] || [ -z "$PORT" ]; then
    echo "Could not read IP/port. Tablet asleep, off church Wi-Fi, or wireless debugging off. Raw:"
    echo "$OUT" | tail -15
    exit 1
  fi
  # The relay found it at the very IP that gave no mDNS reply at all: it never will.
  if [ -s "$MISS" ] && [ "$(cat "$MISS")" = "$IP" ]; then
    mv -f "$MISS" "$NOMDNS"; echo "[$NN] no mDNS on this tablet: next time skip it and wake the relay early"
  fi
}

# tunnel: a fresh ssh forward LOCAL -> IP:PORT through the hop PC.
# Not an ssh ControlMaster: Git Bash's ssh cannot run commands over one, and its
# -O forward/cancel took 60-660 ms each while video flowed through it (12/03/2026): no gain
# over this ~600 ms login, and a hard-killed tab would leave the master holding LOCAL.
tunnel() {
  [ -n "$SSHPID" ] && { kill "$SSHPID" 2>/dev/null; wait "$SSHPID" 2>/dev/null; }  # frees LOCAL
  adb disconnect "$SERIAL" >/dev/null 2>&1
  echo "[$NN] tablet at $IP:$PORT -> local $SERIAL via $HOP"
  # A tab that was killed hard can leave its ssh holding LOCAL (12/17/2026: "port 15500 busy").
  # Free it, but only when the holder is an ssh.exe: nothing else of Filip's gets touched.
  local holder
  holder=$(netstat -ano 2>/dev/null | tr -d '\r' | awk -v p=":$LOCAL" '$2 ~ p"$" && $4 == "LISTENING" {print $5}' | head -1)
  if [ -n "$holder" ] && tasklist //FI "PID eq $holder" //NH 2>/dev/null | grep -qi '^ssh.exe'; then
    echo "[$NN] an old ssh (pid $holder) still holds $LOCAL; closing it"
    taskkill //F //PID "$holder" >/dev/null 2>&1; sleep 0.3
  fi
  ssh -o ExitOnForwardFailure=yes -o ServerAliveInterval=20 -N -L "$LOCAL:$IP:$PORT" "$HOP" &
  SSHPID=$!
  # Ready as soon as ssh listens on LOCAL (usually well under the 1 s it used to sleep).
  local i
  for ((i = 0; i < 30; i++)); do
    (: <>"/dev/tcp/127.0.0.1/$LOCAL") 2>/dev/null && break
    kill -0 "$SSHPID" 2>/dev/null || break
    sleep 0.1
  done
  echo "[$NN] tunnel up at $(ts)"
}
cleanup() { adb disconnect "$SERIAL" >/dev/null 2>&1; [ -n "$SSHPID" ] && kill "$SSHPID" 2>/dev/null; }
trap cleanup EXIT INT TERM

# right_tablet: does this card's own tablet answer on the tunnel? Keeps its address when it does.
right_tablet() {
  local got
  got=$(timeout 5 adb -s "$SERIAL" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n')
  [ -n "$got" ] || return 1
  if [ -n "$SNO" ] && [ "$got" != "$SNO" ]; then
    WRONG=1; rm -f "$CACHE"; adb disconnect "$SERIAL" >/dev/null 2>&1
    echo "[$NN] another tablet has the address $IP now"
    return 1
  fi
  SNO=$got; echo "$IP $PORT $SNO" > "$CACHE"
}

# attach [TRIES]: adb on the tunnel; true when the right tablet answers a shell command.
attach() {
  local n=${1:-10} i
  for ((i = 0; i < n; i++)); do
    kill -0 "$SSHPID" 2>/dev/null || { echo "ssh tunnel died (port $LOCAL busy, or $HOP went off)"; return 1; }
    timeout 5 adb connect "$SERIAL" >/dev/null 2>&1
    right_tablet && return 0
    [ -n "$WRONG" ] && return 1
    adb disconnect "$SERIAL" >/dev/null 2>&1
    sleep 0.5
  done
  echo "adb could not connect to $SERIAL ($(adb devices | tr -d '\r' | grep "$SERIAL"))"
  return 1
}

HOP=$(pick_hop) || { echo "No church PC answers (Projection, NUC and Translation are all off or unreachable)."; exit 1; }
echo "[$NN] going through $HOP at $(ts)"
lookup
tunnel
if ! attach; then
  [ -n "$WRONG" ] || exit 1
  lookup   # by the relay this time: right_tablet threw the old address away
  tunnel
  attach || exit 1
fi
echo "[$NN] its own tablet answers. Opening scrcpy."

# scrcpy ships its own, different adb; that one would restart the shared adb server
# and drop the relay forwards. Hand it the adb on PATH instead (as droid-open.sh does).
adb_path=$(command -v adb)
ADB=$(cygpath -w "$adb_path" 2>/dev/null || echo "$adb_path")
export ADB

# Exit 0 = its window was closed (the tab closed): done. Anything else is a drop: the
# tablet's encoder stops when the lock screen goes away, Wi-Fi blips, adb moved port.
# Reopen at once on the same tunnel; if adb no longer answers there, find the new port
# and open a new tunnel. 5 quick drops in a row = give up and let the tab say so.
quick=0
# H.265 at 4M (12/20/2026): looks the same as H.264 at 8M (A/B on the Director) with half the data.
# The road (adb over ssh over Tailscale, hop on Wi-Fi) carried only 5-6 Mbit/s, so 8M queued
# frames = lag. 1920 stays (1024 made text mush, Filip 12/19/2026). A tablet with no H.265
# encoder fails at once with an encoder error: drop to H.264 for the rest of this tab.
CODEC=h265
SLOG="$(cygpath -u "${TEMP:-/tmp}" 2>/dev/null || echo /tmp)/rd-church-$NN.scrcpy.log"
while :; do
  started=$(date +%s)
  echo "[$NN] scrcpy ($CODEC) starting at $(ts)"
  scrcpy -s "$SERIAL" --video-codec "$CODEC" --max-size 1920 --video-bit-rate 4M --window-title "$TITLE" 2>&1 | tee "$SLOG"
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 0 ] && exit 0
  # Only a fast fail counts: a later drop (lock screen) also logs a MediaCodec error.
  if [ "$CODEC" = h265 ] && [ $(( $(date +%s) - started )) -lt 8 ] && grep -qiE "hevc|h265|encoder" "$SLOG"; then
    echo "[$NN] no H.265 here; using H.264"
    CODEC=h264
    continue
  fi
  echo "[$NN] scrcpy ended by itself (exit $rc) at $(ts); reopening"
  [ $(( $(date +%s) - started )) -lt 10 ] && quick=$((quick + 1)) || quick=0
  [ "$quick" -ge 5 ] && { echo "$NN keeps dropping. Check its Wi-Fi."; exit 1; }
  # Is adb still on that port, and if not, where did it go? One ssh call answers both (an
  # adb call through a dead tunnel would hang for many seconds instead).
  [ -f "$NOMDNS" ] && warm
  NEWPORT=$(find_port "$IP" "$PORT" 7000)
  if [ -n "$NEWPORT" ]; then
    if [ "$NEWPORT" = "$PORT" ]; then
      attach 3 && continue
      echo "[$NN] adb answers on $PORT but not through the tunnel; new tunnel at $(ts)"
    else
      echo "[$NN] adb moved $PORT -> $NEWPORT (mDNS) at $(ts)"
      PORT=$NEWPORT
    fi
    [ -n "$WRONG" ] || { tunnel; attach 5 && continue; }
  fi
  echo "[$NN] looking up its new port with the relay at $(ts)"
  rm -f "$CACHE"
  # The hop PC itself may have gone off mid-session: pick again (first one that answers).
  HOP=$(pick_hop) || { echo "No church PC answers any more (Projection, NUC and Translation)."; exit 1; }
  echo "[$NN] going through $HOP"
  lookup
  tunnel
  attach || exit 1
done
