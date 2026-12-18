$ProgressPreference='SilentlyContinue';$ip='__IP__';$old=__OLD__;$ms=__MS__;$sw=[Diagnostics.Stopwatch]::StartNew()
# Template, not run as a file: church-tablet.sh swaps __IP__, __OLD__ (last adb port, 0 = none)
# and __MS__ (time budget) and sends this to the hop PC (church-tablet.sh HOPS) as -EncodedCommand
# (PowerShell 5.1). Keep it ASCII.
# 1. Knocks on the old port with an adb CNXN: still there = "port OLD" at once.
# 2. Else asks the tablet itself (unicast mDNS from a random UDP port, multicast every 3rd
#    try) for its _adb-tls-connect._tcp port every ~250 ms and knocks on what it hears,
#    until the budget runs out. adbd needs a few seconds to come back after it moves, so one
#    long call here beats several short ssh calls (each costs ~1.5 s of ssh + PowerShell).
# Prints "port N" only when adb answers there, else "none heard=N" (N = mDNS replies from
# that IP: 0 means the tablet does not answer mDNS at all, like the Director, 12/03/2026).
function Knock($p,$to){$b=[byte[]](67,78,88,78,1,0,0,1,0,0,4,0,7,0,0,0,50,2,0,0,188,177,167,177,104,111,115,116,58,58,0)
 try{$c=New-Object Net.Sockets.TcpClient;$a=$c.BeginConnect($ip,$p,$null,$null);if(-not $a.AsyncWaitHandle.WaitOne($to)){$c.Close();return $false};$c.EndConnect($a)
  $s=$c.GetStream();$s.ReadTimeout=$to;$s.Write($b,0,$b.Length);$r=New-Object byte[] 4
  $ok=($s.Read($r,0,4) -eq 4) -and ([Text.Encoding]::ASCII.GetString($r) -match 'STLS|AUTH|CNXN');$c.Close();return $ok}catch{return $false}}
if($old -gt 0 -and (Knock $old 500)){"port $old at $($sw.ElapsedMilliseconds) ms";exit}
$q=[Collections.Generic.List[byte]]::new();$q.AddRange([byte[]](0,0,0,0,0,1,0,0,0,0,0,0))
foreach($l in '_adb-tls-connect','_tcp','local'){$q.Add([byte]$l.Length);$q.AddRange([Text.Encoding]::ASCII.GetBytes($l))};$q.Add(0);$q.AddRange([byte[]](0,12,0,1))
$u=[Net.Sockets.UdpClient]::new(0);$u.Client.ReceiveTimeout=250;$pk=$q.ToArray()
function Skip($d,$o){while($true){$n=$d[$o];if($n -eq 0){return $o+1};if(($n -band 0xC0) -eq 0xC0){return $o+2};$o+=$n+1}}
$tried=@{};$heard=0
for($t=0;$sw.ElapsedMilliseconds -lt $ms;$t++){
 [void]$u.Send($pk,$pk.Length,$ip,5353)
 if($t%3 -eq 0){[void]$u.Send($pk,$pk.Length,'224.0.0.251',5353)}
 try{$ep=[Net.IPEndPoint]::new([Net.IPAddress]::Any,0);$d=$u.Receive([ref]$ep)}catch{continue}
 if($ep.Address.ToString() -ne $ip){continue}
 $heard++
 try{$qd=$d[4]*256+$d[5];$rr=($d[6]*256+$d[7])+($d[8]*256+$d[9])+($d[10]*256+$d[11]);$o=12
  for($i=0;$i -lt $qd;$i++){$o=(Skip $d $o)+4}
  for($i=0;$i -lt $rr;$i++){$o=Skip $d $o;$ty=$d[$o]*256+$d[$o+1];$len=$d[$o+8]*256+$d[$o+9];$o+=10
   if($ty -eq 33){$p=$d[$o+4]*256+$d[$o+5]
    # A port adbd has not opened yet gets a few more knocks (it is still starting up).
    if($tried[$p] -lt 4){$tried[$p]++;if(Knock $p 800){"port $p at $($sw.ElapsedMilliseconds) ms";exit}}};$o+=$len}}catch{}
}
"none heard=$heard at $($sw.ElapsedMilliseconds) ms"
