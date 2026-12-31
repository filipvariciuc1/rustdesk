#!/bin/bash
# Tests that a tablet card opens its own tablet, also after the router gave its address to another one.
# ssh, adb, scrcpy and the relay are stand-ins: no tablet and no church PC is touched.
#   bash tests/android/church-tablet-test.sh [path of a church-tablet.sh, default: the one of this checkout]
R=$(cd "$(dirname "$0")/../.." && pwd); SRC=${1:-$R/android/church-tablet.sh}; BAD=0
W=$(cygpath -m "$(mktemp -d)"); trap 'cd /; rm -rf "$W"' EXIT; export W
check() { if eval "$2"; then echo "ok   $1"; else BAD=$((BAD + 1)); echo "FAIL $1   [shown: $(cat "$W/shown" 2>/dev/null)]"; fi; }
mkdir -p "$W/bin" "$W/temp" "$W/sa" "$W/who"
PORT=$((25000 + RANDOM % 2000))   # not 15505: a real tab of tablet 05 may be open
sed "s#^SA=.*#SA=\$W/sa#; s#^LOCAL=.*#LOCAL=$PORT#" "$SRC" > "$W/church-tablet.sh"; cp "$R/android/church-mdns.ps1" "$W/"
stub() { cat > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
# who/<ip> = the serial of the tablet that has this address now; home = the address of tablet 05
stub ssh <<'EOF'
#!/bin/bash
case "$*" in
  *' -L '*) a="$*"; a=${a#*-L }; p=${a%%:*}; a=${a#*:}; echo "${a%%:*}" > "$W/tunnel"
    exec python -I -c "import socket,time; s=socket.create_server(('127.0.0.1',$p)); time.sleep(60)";;
  *EncodedCommand*) echo 'port 40001 at 5 ms'; echo 40001;;
esac
EOF
stub adb <<'EOF'
#!/bin/bash
case "$*" in
  connect*) echo "connected to $2";;
  *ro.serialno*) cat "$W/who/$(cat "$W/tunnel")"; echo;;
  *'echo ok'*) echo ok;;
  *ro.product.model*) echo SAME;;
esac
EOF
stub scrcpy <<'EOF'
#!/bin/bash
cat "$W/who/$(cat "$W/tunnel")" >> "$W/shown"; echo >> "$W/shown"
if [ -f "$W/drop" ]; then bash "$W/drop"; rm "$W/drop"; exit 1; fi
exit 0
EOF
stub node <<'EOF'
#!/bin/bash
case "$*" in *' adb '*) echo "relay" >> "$W/relay"; echo "inet $(cat "$W/home")/24"; echo TLSPORT=40001; echo SNO=SER05; echo 'LISTEN 0 4 *:40001 *:*';; esac
EOF
for t in curl netstat tasklist taskkill; do printf '#!/bin/bash\nexit 0\n' > "$W/bin/$t"; chmod +x "$W/bin/$t"; done
export PATH=$(cygpath -u "$W")/bin:$PATH TEMP=$W/temp; unset DROID_LOG
open() { : > "$W/shown"; : > "$W/relay"; timeout 100 bash "$W/church-tablet.sh" 05 > "$W/out" 2>&1; }

echo 10.0.0.5 > "$W/home"; printf SER05 > "$W/who/10.0.0.5"
open; check 'first open: found through the relay' 'grep -qx SER05 "$W/shown" && [ -s "$W/relay" ]'
open; check 'second open: from the kept address, no relay call' 'grep -qx SER05 "$W/shown" && [ ! -s "$W/relay" ]'
printf SER09 > "$W/who/10.0.0.5"; printf SER05 > "$W/who/10.0.0.7"; echo 10.0.0.7 > "$W/home"
open; check 'another tablet has the address: the card still opens its own' '[ "$(cat "$W/shown")" = SER05 ]'
open; check 'and the new address is kept' '[ "$(cat "$W/shown")" = SER05 ] && [ ! -s "$W/relay" ]'
echo 'printf SER11 > "$W/who/10.0.0.7"; printf SER05 > "$W/who/10.0.0.8"; echo 10.0.0.8 > "$W/home"' > "$W/drop"
open; check 'the address changes hands while it is open: it finds its own again' '[ "$(sort -u "$W/shown")" = SER05 ] && [ "$(grep -c . "$W/shown")" = 2 ]'
echo '10.0.0.8 40001' > "$W/temp/rd-church-05.addr"; open
check 'an address kept by an older version is not trusted' 'grep -qx SER05 "$W/shown" && [ -s "$W/relay" ]'
echo; [ $BAD = 0 ] && echo "all passed" || { echo "$BAD FAILED"; tail -20 "$W/out"; exit 1; }
