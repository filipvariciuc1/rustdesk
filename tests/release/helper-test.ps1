# Tests release-helper.ps1 -Do busy with made-up programs and links. Reads nothing real, changes nothing.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/release/helper-test.ps1 [-Helper <path>]
param([string]$Helper = (Join-Path $PSScriptRoot '..\..\release-helper.ps1'))
$global:P = @(); $global:T = @(); $global:U = @(); $global:CimFails = $false
# Functions win over cmdlets, and the helper runs in a child scope, so it gets these.
function Get-Process { $global:P | Where-Object Name -eq 'rustdesk.exe' | ForEach-Object { [pscustomobject]@{ Id = $_.ProcessId } } }
function Get-CimInstance { if (-not $global:CimFails) { $global:P } }
function Get-NetTCPConnection { $global:T }
function Get-NetUDPEndpoint { $global:U }
function Prog($id, $parent, $name, $cmd) { [pscustomobject]@{ ProcessId = $id; ParentProcessId = $parent; Name = $name; CommandLine = $cmd } }
function Tcp($id, $ip, $port) { [pscustomobject]@{ OwningProcess = $id; RemoteAddress = $ip; RemotePort = $port } }
function Udp($id, $ip, $port) { [pscustomobject]@{ OwningProcess = $id; LocalAddress = $ip; LocalPort = $port } }
# As seen on the PC with no session: service and --server run as SYSTEM, so their command line is empty.
$rest = (Prog 10 1 'rustdesk.exe' $null), (Prog 11 10 'rustdesk.exe' $null), (Prog 12 2 'rustdesk.exe' '"C:\Program Files\RustDesk\RustDesk.exe" --tray')
$window = Prog 20 2 'rustdesk.exe' '"C:\Program Files\RustDesk\RustDesk.exe"'
$restUdp = (Udp 11 '0.0.0.0' 59704), (Udp 11 '0.0.0.0' 21119)
$bad = 0
function Check($what, $want) {
  $out = @(& $Helper -Do busy)
  $got = if ($out | Where-Object { $_ -ne 'checked' }) { 'busy' } else { 'free' }
  if ($got -ne $want) { $script:bad++; "FAIL $what (want $want, got $got): $($out -join ' | ')" } else { "ok   $what" }
}
$global:P = $rest; $global:U = $restUdp;                                        Check 'at rest, window closed' free
$global:P = $rest + $window;                                             Check 'at rest, window open' free
$global:T = @(Tcp 20 '203.0.113.5' 443);                                 Check 'short web call' free
$global:T = @(Tcp 20 '203.0.113.5' 21117);                               Check 'session over a relay (TCP)' busy
$global:T = @(); $global:U = $restUdp + (Udp 20 '192.168.0.3' 63739);           Check 'PC session over WebRTC or UDP' busy
$global:U = $restUdp + (Udp 11 '192.168.0.3' 63740);                     Check 'someone connected to this PC over UDP' busy
$global:U = @($restUdp[0], $restUdp[1], (Udp 99 '0.0.0.0' 5353));        Check 'UDP of another program' free
$global:U = $restUdp; $global:P = $rest + $window + (Prog 30 20 'rdp-view.exe' 'rdp-view.exe'); Check 'seat tab' busy
$global:P = $rest + $window; $global:CimFails = $true;                          Check 'programs cannot be listed' busy
$global:P = @(); $global:CimFails = $false; $global:U = @();                           Check 'RustDesk not running' free
if ($bad) { "$bad FAILED"; exit 1 }
'all passed'
