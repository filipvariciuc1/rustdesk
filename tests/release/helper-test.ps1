# Tests release-helper.ps1 -Do busy and -Do service with made-up programs, links and a made-up service. Reads nothing real, changes nothing.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/release/helper-test.ps1 [-Helper <path>]
param([string]$Helper = (Join-Path $PSScriptRoot '..\..\release-helper.ps1'))
$global:P = @(); $global:T = @(); $global:U = @(); $global:Fails = ''
# Functions win over cmdlets, and the helper runs in a child scope, so it gets these.
function Get-Process { $global:P | Where-Object Name -eq 'rustdesk.exe' | ForEach-Object { [pscustomobject]@{ Id = $_.ProcessId } } }
# Each list also holds something of another program, as on every PC that runs. $global:Fails names a list that Windows cannot give.
function Get-CimInstance { [CmdletBinding()]param($Name) if ($global:Fails -match 'programs') { Write-Error 'no memory' } else { Prog 4 0 'System' $null; $global:P } }
function Get-NetTCPConnection { [CmdletBinding()]param($State) if ($global:Fails -match 'tcp') { Write-Error 'no memory' } else { Tcp 4 '0.0.0.0' 0 'Listen'; $global:T } }
function Get-NetUDPEndpoint { [CmdletBinding()]param() if ($global:Fails -match 'udp') { Write-Error 'no memory' } else { Udp 4 '0.0.0.0' 137; $global:U } }
function Prog($id, $parent, $name, $cmd) { [pscustomobject]@{ ProcessId = $id; ParentProcessId = $parent; Name = $name; CommandLine = $cmd } }
function Tcp($id, $ip, $port, $state = 'Established') { [pscustomobject]@{ OwningProcess = $id; RemoteAddress = $ip; RemotePort = $port; State = $state } }
function Udp($id, $ip, $port) { [pscustomobject]@{ OwningProcess = $id; LocalAddress = $ip; LocalPort = $port } }
# As seen on the PC with no session: service and --server run as SYSTEM, so their command line is empty.
$rest = (Prog 10 1 'rustdesk.exe' $null), (Prog 11 10 'rustdesk.exe' $null), (Prog 12 2 'rustdesk.exe' '"C:\Program Files\RustDesk\RustDesk.exe" --tray')
$window = Prog 20 2 'rustdesk.exe' '"C:\Program Files\RustDesk\RustDesk.exe"'
$restUdp = (Udp 11 '0.0.0.0' 59704), (Udp 11 '0.0.0.0' 21119)
$bad = 0
# free = "checked" and nothing else, unknown = the check says so and leaves "checked" out. release.sh installs on free only.
function Check($what, $want) {
  $out = @(& $Helper -Do busy)
  $got = if ($out.Count -eq 1 -and $out[0] -eq 'checked') { 'free' } elseif ($out -like 'unknown*' -and $out -notcontains 'checked') { 'unknown' } else { 'busy' }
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
$global:P = $rest + $window
$global:Fails = 'programs';                                              Check 'programs cannot be listed' unknown
$global:T = @(Tcp 20 '203.0.113.5' 21117); $global:Fails = 'tcp udp';    Check 'ports cannot be listed, with a session over a relay' unknown
$global:T = @();                                                         Check 'ports cannot be listed' unknown
$global:Fails = 'udp';                                                   Check 'UDP ports cannot be listed' unknown
$global:Fails = 'tcp';                                                   Check 'TCP links cannot be listed' unknown
$global:Fails = ''
# The service is gone (an install that failed half way): the open window is the way in now, and holds the two ports.
$global:P = @($window); $global:U = (Udp 20 '0.0.0.0' 50001), (Udp 20 '0.0.0.0' 21119)
                                                                         Check 'service gone, only the window is open' free
$global:U += Udp 20 '192.168.0.3' 63739;                                 Check 'service gone, a session through the window' busy
# A window that was started as administrator shows no command line, like --server.
$global:P = $rest + (Prog 20 2 'rustdesk.exe' $null); $global:U = $restUdp
                                                                         Check 'window started as administrator' free
$global:U = $restUdp + (Udp 20 '192.168.0.3' 63739);                     Check 'window started as administrator, one UDP session' busy
# The check run from an administrator window sees every command line.
$global:P = (Prog 10 1 'rustdesk.exe' '"C:\Program Files\RustDesk\RustDesk.exe" --service'), (Prog 11 10 'rustdesk.exe' '"C:\Program Files\RustDesk\RustDesk.exe" --server')
$global:U = $restUdp;                                                    Check 'at rest, seen by an administrator' free
$global:U = $restUdp + (Udp 11 '192.168.0.3' 63740);                     Check 'connected over UDP, seen by an administrator' busy
$global:P = @(); $global:U = @();                                        Check 'RustDesk not running' free

# -Do service: starts a service that stands still, and says how it is after that
$global:Started = 0; $global:StartWorks = $true
function Get-Service { if ($global:Svc) { [pscustomobject]@{ Status = $global:Svc } } }
function Start-Process { $global:Started++; if ($global:StartWorks) { $global:Svc = 'Running' } else { throw 'no memory' } }
function Start-Sleep { }
function Service($what, $before, $want, $starts) {
  $global:Svc = $before; $global:Started = 0
  $last = @(& $Helper -Do service)[-1]
  if ($last -ne $want -or $global:Started -ne $starts) { $script:bad++; "FAIL $what (want $want with $starts starts, got $last with $global:Started)" } else { "ok   $what" }
}
Service 'the service runs: nothing is started' 'Running' 'Running' 0
Service 'the service stands still: started' 'Stopped' 'Running' 1
$global:StartWorks = $false
Service 'it cannot be started: says so' 'Stopped' 'Stopped' 1
Service 'there is no service any more' $null 'missing' 0

# -Do tell: "told" only when the notification was there and somebody could see it. release.sh takes anything else for "he does
# not know", and it finds "told" in any line, so every line counts here, also one before an error.
# In a PowerShell of its own, without a try around the helper: one here would stop it at errors that it runs past for real.
# What Windows says is made up: state 5 = it takes messages, 1 = locked, 2 = something is full screen; idle = seconds since the last input.
Add-Type 'public static class FakeWin { public static int State, Idle;
  public static int SHQueryUserNotificationState(out int state) { state = State; return 0; }
  public static bool GetLastInputInfo(uint[] i) { i[1] = unchecked((uint)(System.Environment.TickCount - Idle * 1000)); return true; } }'
$made_up = @'
function Start-Sleep { }
function Add-Type { if ($args -contains '-PassThru' -and -not $RealWin) { [FakeWin] } else { Microsoft.PowerShell.Utility\Add-Type @args } }
function New-Object { if ($Fails) { Write-Error 'no memory' } else {
  $n = [pscustomobject]@{ Icon = $null; Visible = $false }
  $n | Add-Member ScriptMethod ShowBalloonTip { $global:Shown = $args[2] }; $n | Add-Member ScriptMethod Dispose { }; $n } }
'@
function RunTell($fails, $real_win) {  # sets $said (all lines) and $saw (the text that was shown)
  $ps = [powershell]::Create(); $ps.Runspace.SessionStateProxy.SetVariable('Fails', $fails); $ps.Runspace.SessionStateProxy.SetVariable('RealWin', $real_win)
  try { $null = $ps.AddScript("$made_up`n& '$Helper' -Do tell -Text words | ForEach-Object { `$global:Said += @(`$_) }").Invoke() } catch { }
  $script:said = @($ps.Runspace.SessionStateProxy.GetVariable('Said')); $script:saw = $ps.Runspace.SessionStateProxy.GetVariable('Shown'); $ps.Dispose()
}
function Tell($what, $want, $state = 5, $idle = 0, $fails = $false) {
  [FakeWin]::State = $state; [FakeWin]::Idle = $idle; RunTell $fails $false
  $shown = if ($want) { 'words' } else { $null }
  if (($said -contains 'told') -ne $want -or $saw -ne $shown) { $script:bad++; "FAIL $what (said: $($said -join ' | '), shown: $saw)" } else { "ok   $what" }
}
Tell 'the notification is shown: told' $true
Tell 'it cannot be made: not told' $false 5 0 $true
Tell 'the PC is locked: not shown, not told' $false 1
Tell 'something is full screen: not shown, not told' $false 2
Tell 'nobody was at the PC for ten minutes: not shown, not told' $false 5 600
Tell 'the last input was a minute ago: told' $true 5 60
RunTell $false $true  # the real question to Windows, but still nothing is shown
if ("$said" -match '^(told|not shown: .*state [1-7] .* \d[\d,]* s ago)$') { "ok   Windows really answers: $said" } else { $bad++; "FAIL Windows really answers (said: $said)" }

$odd = @([IO.File]::ReadAllBytes((Resolve-Path $Helper)) | Where-Object { ($_ -lt 32 -and $_ -notin 9, 10, 13) -or $_ -gt 126 })
if ($odd) { $bad++; "FAIL the helper holds characters nobody sees: $($odd -join ',')" } else { 'ok   no hidden characters in the helper' }
if ($bad) { "$bad FAILED"; exit 1 }
'all passed'
