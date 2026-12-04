# release-helper.ps1, used by release.sh. ASCII only.
#   -Do busy  : prints one line per reason the PC RustDesk is in use (empty = safe to reinstall)
#   -Do setup : (re)creates the scheduled tasks RustDeskPowerRelease (every 15 min, installs pending
#               builds) and RustDeskPowerReleaseNow (on demand, run by the post-commit hook)
param([string]$Do = 'busy')
if ($Do -eq 'busy') {
  $ids = @(Get-Process rustdesk -EA SilentlyContinue | ForEach-Object Id)
  if (-not $ids) { exit 0 }
  # A remote session (out or in, relay or direct, seat RDP) is a TCP link from a RustDesk process.
  # At rest RustDesk holds none (hbbs is UDP). 80/443 = short web calls (sync hub), not sessions.
  Get-NetTCPConnection -State Established -EA SilentlyContinue |
    Where-Object { $ids -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1$)' -and $_.RemotePort -notin 80,443 } |
    ForEach-Object { 'session: pid {0} -> {1}:{2}' -f $_.OwningProcess, $_.RemoteAddress, $_.RemotePort }
  # Android tabs (conhost + scrcpy) and seat tabs (rdp-view) are child programs of RustDesk.
  Get-CimInstance Win32_Process -EA SilentlyContinue |
    Where-Object { $ids -contains [int]$_.ParentProcessId -and $_.Name -ne 'rustdesk.exe' -and $_.CommandLine -notlike '*Get-CimInstance*' } |
    ForEach-Object { 'tab program: {0} (pid {1})' -f $_.Name, $_.ProcessId }
  exit 0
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
