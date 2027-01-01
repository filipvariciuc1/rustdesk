# release-helper.ps1, used by release.sh. ASCII only.
#   -Do busy  : prints one line per reason the PC RustDesk is in use, then "checked". Only "checked" =
#               safe to reinstall. "unknown: ..." without "checked" = Windows gave no answer: do not install.
#   -Do service : after a failed install. Starts the RustDesk service if it stands still (it is the way in from outside);
#               the last line is how it is then: Running, Stopped, ... or missing
#               (missing = nothing to start: release.sh installs again)
#   -Do tell -Text <words> : a Windows notification (up to 255 characters), only when somebody can see it now.
#               Prints "told" after it, and only then; else why not: release.sh asks again with its next run
#   -Do setup : (re)creates the scheduled tasks RustDeskPowerRelease (every 15 min, installs pending
#               builds) and RustDeskPowerReleaseNow (on demand, run by the post-commit hook)
param([string]$Do = 'busy', [string]$Text = '')
if ($Do -eq 'busy') {
  # A list that Windows cannot give (it does that when memory is short) is not "nothing there". None of the three is
  # ever empty on a PC that runs, so an empty one counts as no answer too.
  try {
    $all = @(Get-CimInstance Win32_Process -EA Stop)
    $tcp = @(Get-NetTCPConnection -EA Stop)
    $udp = @(Get-NetUDPEndpoint -EA Stop)
  } catch { $all = @() }
  if (-not ($all.Count -and $tcp.Count -and $udp.Count)) { 'unknown: Windows could not list the programs or their ports'; exit 0 }
  $ids = @($all | Where-Object Name -eq 'rustdesk.exe' | ForEach-Object { [int]$_.ProcessId })
  if (-not $ids.Count) { 'checked'; exit 0 }
  # A remote session (out or in, relay or direct, seat RDP) is a TCP link from a RustDesk process.
  # At rest RustDesk holds none (hbbs is UDP). 80/443 = short web calls (sync hub), not sessions.
  $tcp |
    Where-Object { $_.State -eq 'Established' -and $ids -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1$)' -and $_.RemotePort -notin 80,443 } |
    ForEach-Object { 'session: pid {0} -> {1}:{2}' -f $_.OwningProcess, $_.RemoteAddress, $_.RemotePort }
  # Or it runs over UDP or WebRTC (direct sessions, on by default), and then there is no TCP link at all.
  # At rest only the process that others connect to holds UDP: 21119 (LAN discovery) and one port to hbbs. That is
  # --server, or the open window when the service is gone: then it is no session, and the install repairs the service.
  # Every other RustDesk process holds none; a few seconds of LAN discovery only delay an install.
  # Never go by the command line: it reads empty for --server, and for a window started as administrator.
  $way_in = @($udp | Where-Object LocalPort -eq 21119 | ForEach-Object { [int]$_.OwningProcess })
  $udp |
    Where-Object { $ids -contains [int]$_.OwningProcess -and $_.LocalPort -ne 21119 -and $_.LocalAddress -notmatch '^(127\.|::1$)' } |
    Group-Object OwningProcess | ForEach-Object {
      $rest = if ($way_in -contains [int]$_.Name) { 1 } else { 0 }
      if ($_.Count -gt $rest) { 'session over UDP: pid {0} holds {1} UDP ports, {2} at rest' -f $_.Name, $_.Count, $rest }
    }
  # Android tabs (conhost + scrcpy) and seat tabs (rdp-view) are child programs of RustDesk.
  $all |
    Where-Object { $ids -contains [int]$_.ParentProcessId -and $_.Name -ne 'rustdesk.exe' -and $_.CommandLine -notlike '*Get-CimInstance*' } |
    ForEach-Object { 'tab program: {0} (pid {1})' -f $_.Name, $_.ProcessId }
  'checked'
  exit 0
}
if ($Do -eq 'service') {
  $state = { [string](Get-Service RustDesk -EA SilentlyContinue).Status }
  if ((& $state) -eq 'Stopped') {  # as administrator, the same way install.ps1 does it
    try { Start-Process sc.exe -ArgumentList 'start RustDesk' -Verb RunAs -WindowStyle Hidden -Wait } catch { "could not start it: $_" }
  }
  foreach ($i in 1..10) { if ((& $state) -in 'Running', '') { break }; Start-Sleep 2 }
  $now = & $state; if ($now) { $now } else { 'missing' }
  exit 0
}
if ($Do -eq 'tell') {
  $ErrorActionPreference = 'Stop'  # whatever goes wrong here: no "told"
  # The message stands for 10 seconds and is gone after that, and Windows does not say whether it showed it. So only while
  # Windows takes messages (state 5; locked, full screen or no desktop is another one) and somebody is at the PC.
  $win = Add-Type -PassThru -Namespace ReleaseHelper -Name Win -MemberDefinition @'
[DllImport("shell32.dll")] public static extern int SHQueryUserNotificationState(out int state);
[DllImport("user32.dll")] public static extern bool GetLastInputInfo([In, Out] uint[] sizeAndTime);
'@
  $state = 0; $null = $win::SHQueryUserNotificationState([ref]$state)
  $last = [uint32[]](8, 0); $null = $win::GetLastInputInfo($last)
  $idle = (([int64][Environment]::TickCount - $last[1]) -band 4294967295) / 1000  # the clock of both starts again at 2^32
  if ($state -ne 5 -or $idle -gt 120) { 'not shown: Windows is in state {0} (5 = it takes messages), last input {1:n0} s ago' -f $state, $idle; exit 0 }
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $n = New-Object System.Windows.Forms.NotifyIcon
  $n.Icon = [System.Drawing.SystemIcons]::Warning; $n.Visible = $true
  $n.ShowBalloonTip(10000, 'RustDesk Power', $Text, [System.Windows.Forms.ToolTipIcon]::Warning)
  Start-Sleep 10; $n.Dispose(); 'told'; exit 0
}
if ($Do -eq 'setup') {
  $bash = 'C:\Program Files\Git\bin\bash.exe'
  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
  $pri = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
  $a1 = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless `"$bash`" -lc `"cd /c/dev/rustdesk-power && ./release.sh --install-pending`""
  $t1 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 15)
  $set.MultipleInstances = 'IgnoreNew'
  Register-ScheduledTask -TaskName RustDeskPowerRelease -Action $a1 -Trigger $t1 -Settings $set -Principal $pri -Force -Description 'rustdesk-power: installs PC/phone builds that waited (release.sh --install-pending)' | Out-Null
  $a2 = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless `"$bash`" -lc `"cd /c/dev/rustdesk-power && ./release.sh`""
  $set.MultipleInstances = 'Parallel'
  Register-ScheduledTask -TaskName RustDeskPowerReleaseNow -Action $a2 -Settings $set -Principal $pri -Force -Description 'rustdesk-power: build + install after a commit (post-commit hook runs it)' | Out-Null
  foreach ($n in 'RustDeskPowerRelease','RustDeskPowerReleaseNow') { $t = Get-ScheduledTask $n; '{0}: {1} {2}' -f $n, $t.Actions.Execute, $t.Actions.Arguments }
}
