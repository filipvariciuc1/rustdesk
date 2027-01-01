# rustdesk-power (Filip's RustDesk fork, branch `power-buttons`)

## Release: Filip's PC and phone always run the newest build (permanent rule, 12/04/2026)
- Filip: "make sure theyre always up to date as you are fixing and tweaking and releasing new ones to my phone/pc".
- Every commit, merge or pull on `power-buttons` releases by itself: `.git/hooks/post-commit`, `post-merge` and
  `post-rewrite` (a pull with rebase) run task `RustDeskPowerReleaseNow`
  = `./release.sh` (builds only what changed: Rust dll by git fingerprint, PC app, phone APK with the next
  build number; then installs both and checks them). For a change you want on his devices before committing,
  run `./release.sh --with-edits` yourself in the background. Log: `latest.txt` in
  `C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release/`; state in `.git/release-state`.
- Since 12/31/2026 it builds the commit, not the folder: while `src`, `libs`, `flutter` or `android` hold edits that are
  not committed, it waits (`wait_clean=1` in the state) and the 15-min task builds once they are committed or gone.
- Nothing is built or installed while the folder is not on `power-buttons`, or git stands half way through a merge, rebase or
  cherry-pick. `--with-edits` does not get around that.
- A wait (edits, a stray new file, the branch) is logged once with the file names; after 24 hours Windows shows one
  notification per wait (`wait_since`, `wait_told`). The same for a PC install that waits because RustDesk looks in use
  (`pc_wait_since`, `pc_wait_told`): a port that only looks like a session ends only when RustDesk starts anew.
- "He knows" (`*_told`) is written down only when the helper printed `told`. Since 01/01/2027 it shows a notification only while
  Windows takes them (`SHQueryUserNotificationState` = 5: not locked, nothing full screen) and the last input is at most two
  minutes old: the balloon is gone after 10 seconds, and Windows does not say whether it was seen. Else the 15-min task asks
  again until he is there, with one log each time (`could NOT tell Filip (not shown: ...)`).
- `--with-edits` counts only for the run it was asked for. What a cut-off run leaves in `.git/release.rerun` goes out as an
  ordinary release.
- A build that fails or is cut off is tried once more by the 15-min task and never installed; after the second time
  Windows shows a notification. A Release folder (`pc_sig`) or phone app (`phone_sig`) that someone built by hand since is built
  again, not installed.
- A PC install is good only when `install.ps1` says so and the three files in `C:\Program Files\RustDesk` are the ones that were
  built: `install.ps1` looks at the time of `app.so`, which stays the same when only Rust changed.
- A PC install that fails is tried three times per build (`pc_installs`; every try closes RustDesk), then one notification; a
  later commit gives one more try. After a failed install `release-helper.ps1 -Do service` starts the RustDesk service if
  it stands still; while `pc_service=down` the 15-min task repeats that, and he is told at once. The limit of three holds only
  while the service runs: the installer deletes it first and makes it last, and only an install brings a missing one back. So
  there is one more try every six hours then (`pc_install_at`), not every 15 minutes: each closes RustDesk, and "Stop service" in
  its own settings is a cause that stays (the installer makes no service while it is set).
- `pc_install_told` is `1` (he knows that it was given up) or `down` (he knows that the service does not run): each is told once
  per build, and again only when it changes from one to the other.
- While the service is missing, a good build that waits goes in before a newer one is made: that one may not build.
- A phone install that fails is tried three times per build too (`phone_installs`), then one notification.
- It never installs over a live RustDesk session on the PC (`release-helper.ps1 -Do busy`: TCP links, UDP ports (WebRTC and
  direct sessions have no TCP link), or tab programs) or while the phone app is on screen: it marks it pending and task
  `RustDeskPowerRelease` (every 15 min, `--install-pending`) retries. At rest only the process that holds UDP 21119 holds one
  more UDP port: `--server`, or the open window when the service is gone (then it is no session, and the install repairs it).
  "unknown" = Windows could not list something: it waits. Phone over the relay only on Wi-Fi.
- While a phone build has its edits in the tree, `.git/phone-build` holds its process id and the three files as they were.
  `android/build-phone.sh --undo` takes back only those edits, never while that build still runs.
- Tests: `tests/release/` (`helper-test.ps1`, `build-phone-test.sh`, `parts-test.sh` = single functions of `release.sh`,
  `release-test.sh` = the whole script with stand-ins).
- Known, not done (last reading, 01/01/2027; line numbers of `6a513c301`; all unlikely; cures (1) to (4) were tried in a scratch copy):
  (1) "Its service is running" can be false in a last message: the helper looks once, and a service that dies a moment later counts as
  running. `release-helper.ps1`, before line 53: `if ((& $state) -eq 'Running') { Start-Sleep 10 }`.
  (2) A PC that is up to date can count as failed (he ran `install.ps1` himself, or it gave up at 180 s although all was in): one more
  install or a wrong "could not be updated". End of `mend_service`: service runs and the three files are `pc_sig` = `pc_pending` 0.
  (3) In the 6-hour pause a new build throws the good one away; if the new one fails, nothing repairs the PC any more. `release.sh:312`:
  `[ "$(get pc_pending)" = 1 ]` in place of `install_pc_due`.
  (4) A phone app built by hand with the same number passes for the good one: line 237 belongs behind the check of `phone_sig`.
  With the cures of (2) to (4) `parts-test.sh` goes red in 7 places until `reset` empties its made-up Program Files too.
  (5) "Stop service" chosen in RustDesk's settings makes every release fail and closes the window 4 times a day: do not repeat while
  `stop-service` is `Y` in `RustDesk2.toml`. (6) "Do not disturb" hides the message, and a session that moves the mouse counts as Filip:
  a real Windows notification, as in `core_main.rs:317`. (7) "This PC may not be reachable from outside" shows only on that PC: send it to
  the phone too. (8) "It keeps the version it has" is also said when the service is gone: leave it out while `pc_service=down`.
- The phone's Rust (`librustdesk.so`) is a prebuilt: a Rust-only change reaches the PC only.
- Phone versionCode = 2000 + `--build-number` (arm64 split). The phone went to 4074 on 12/04/2026 and is on **4092** (12/20/2026, `.git/release-state`) (a release.sh
  bug passed 2074); it cannot go back down without an uninstall (never), so 4xxx is now normal and release.sh
  just takes the next number.
- Fresh clone or lost hook: `./release.sh --setup`. Undo: delete `.git/hooks/post-commit`, `post-merge`, `post-rewrite`,
  `Unregister-ScheduledTask RustDeskPowerRelease,RustDeskPowerReleaseNow -Confirm:$false`.

## Build (Windows)
- Flutter **3.24.5 only**: `PATH=/c/dev/tools/flutter-rustdesk/bin:$PATH flutter build windows --release`
  from `flutter/`. Dart/C++ only takes ~40 s. Never run `flutter_rust_bridge_codegen`.
- The running fork locks `flutter/build/windows/x64/runner/Release/*`. Before building, rename
  each locked file to `*.old-running` and copy it back (see the loop in git history / handoffs),
  then stop the fork (`Get-Process rustdesk | ? Path -like 'C:\dev\*'`) and relaunch.
- Never kill the stock `C:\Program Files\RustDesk\RustDesk.exe` (service).
- Only the installed copy opens a window (`core_main.rs`, 12/05/2026): any other exe started with no
  arguments (staging `%LOCALAPPDATA%\Programs\RustDesk-Power`, the dev build) starts the installed one
  and quits, because it cannot reach the service ("Not ready", every PC offline). Dev runs: set
  `CHURCH_DEV=1` (or `CHURCH_TEST_ANDROID`).

## Traps
- Almost every Dart file and `windows/runner/main.cpp` is **CRLF**. Edit with a CRLF-aware tool.
- `flutter/pubspec.lock` carries changes that are not ours: never commit or stash it.
  Commit by pathspec.
- Push: `git ls-remote origin refs/heads/power-buttons` must equal the parent of the new commit,
  then `git push origin power-buttons` (`pull --rebase` refuses while the tree is dirty).

## Phone app (Android) + PC sync
- Phone app id `church.maranatharo.rustdesk`, built with `android/build-phone.sh <scratch dir> <build number>`
  (signing key from `vault`; build files restored on exit). Build numbers: see Release above (4xxx since 12/04/2026);
  build, `adb install -r` only, never clear data or uninstall. Never commit `flutter/pubspec.lock`,
  bridge files, jniLibs, `key.properties`, `church.jks`, or the applicationId/label edits.
- Sync (`flutter/lib/common/church_sync.dart`) keeps recents + order, favorites, names, tabs, sort and
  the Android devices list 1:1. Each app posts its doc to the cloud hub first (`kChurchSyncHub`,
  Cloudflare Worker + D1 in `church-sync-hub/`), then the phone tries the PC on the LAN (`:21190`, never
  21118). Works with the PC app closed or the PC off, phone on mobile data; at least one side needs
  internet at a time. Never sync `hash`, passwords, `rdp_*`/`os-*`, `_opt`, `access_token`.
- Free limits: PC posts every 5 s (~17.3k req/day), phone every 8 s while open; Workers free tier is
  100k req/day; D1 writes only on change. Never Cloudflare KV (1k writes/day), never a paid plan.
- Undo the hub: `cd church-sync-hub && npx wrangler delete church-sync` + `npx wrangler d1 delete church-sync`.
  Never commit `church-sync-hub/.wrangler/`.
- Peer names live in `peers/<id>.toml` under `[options]` as `alias = '...'` (absent = empty). On the
  phone write as root with `cat tmp > file` (keeps owner `u0_a129`), never `sed -i` there. Git Bash
  mangles `/data/...` adb paths: `export MSYS_NO_PATHCONV=1` first.
- A phone in Doze (screen off) gives the app no internet, so it only syncs while open on screen (it
  syncs on resume). For tests with the screen off: `cmd deviceidle tempwhitelist -d 60000 church.maranatharo.rustdesk`.
- Test card for sync tests: `192.168.0.3` only, never church PC favorites, tablets, Casita or S24 cards.
  Never write to the RustDesk address book (`POST /api/ab` overwrites it all).
- The PC app is `C:\Program Files\RustDesk\RustDesk.exe`: UI = the process with a MainWindowHandle,
  `CloseMainWindow()` closes it (21190 goes away), `Start-Process` reopens. Never kill the service.

## Design notes
- No separate start window: the hidden main window opens the remote tab window with a
  "New tab" (`kComputersTabKey`) that is the stock `DesktopHomePage(asTab: true)`.
  `asTab` skips the window method handler, quit listener and uni links (they belong to main).
- Rust sends peer lists and online dots to the main window only; main forwards them to tab
  windows (`forwardPeerEventsToTabs` in `computers_tab.dart`).
- A second launch sends `rustdesk-church://home` to the running app (`main.cpp`).

## Android tabs (scrcpy) traps
- A device tab is scrcpy's own window, as an owned popup kept over the tab page (`flutter/lib/desktop/pages/android_tab.dart`). Never `SetParent` it.
- Devices come from `%APPDATA%\RustDesk\config\church-android.json` (format in `flutter/lib/common/church_android.dart`). The Bash tool sees a shadow of AppData: read and write that file with PowerShell only.
- Never show the devices as fake peers in Favorites (36 cards bury the PCs).
- Never use scrcpy's bundled `adb.exe`, never `adb kill-server` (drops the relay forwards): `android/droid-open.sh` hands scrcpy the adb on PATH.
- Never edit `C:\dev\SongAlert\tool\scrcpy-church.sh`; never scrcpy a church tablet over `remote-hands.mjs bridge` (750 MB/month cap).
- No `uiautomator dump` or `monkey` on the OnePlus. The S24 is his wife's phone: never test-open it.
- Never the `flutter` on PATH (3.44); only `C:/dev/tools/flutter-rustdesk/bin/flutter`.
- A console program started straight from Dart pops a console window: go through `conhost.exe --headless` or Win32 calls.
- The fork UI ignores posted clicks. Test switch: start the exe with `CHURCH_TEST_ANDROID=<device id>`; that device's tab opens 3 s later.
- PowerShell passes `$null` to a `string` P/Invoke parameter as `""`: `FindWindow` needs `[NullString]::Value`.
- Never name a class `AndroidView` (Flutter has one). The list is the "Android" peer tab (`AndroidPeersView`, `AndroidPeerCard`, `ChurchAndroid.peersModel`).
- Church tablet cards (Director `00`, `01`-`30`) run `android/church-tablet.sh NN`, never `scrcpy-church.sh NN` straight: that script takes the FIRST high listening port, and a tablet can listen on two. The Director had `41213` (accepts TCP, never answers adb, even though `service.adb.tls.port` was empty) and `33761` (real adbd), 12/03/2026. The helper knocks on each from the Projection PC with an adb CNXN and keeps the one that answers. Director proven open from its card 12/03/2026 (look only: it is the worship director's live tablet, never click its picture).
- A lock screen's PIN pad is FLAG_SECURE: every mirror (scrcpy too) shows it black, no flag fixes it. The tab's "PIN pad" button (`_AndroidPinPad`, `android/droid-pin.sh`) wakes the device, swipes up, and sends digits as key events (mouse, or the PC keyboard: digits, Backspace, Enter while the pad has focus; its buttons sit in `ExcludeFocus` so Enter always means OK); church tablets use serial `127.0.0.1:(15500+NN)`. conhost `--headless` drops the exit code: the script's last line `OK` means it worked. Director auto-unlock (Filip 12/19/2026, "make the PIN pad unlock it automatically"): its lock PIN is in the DPAPI vault as `songalert-director-pin`, named by `"pinVault"` in its church-android.json entry; `droid-pin.sh unlock <vault name> <serial>` reads it with `vault pipe` and taps each digit at its `content-desc` bounds. The tab tries it once per lock and only while its window is in front. Never write the PIN into the repo, church-android.json, a log or a commit; never retry a failed PIN in a loop; never auto-unlock a tab that is not in front (keeps the live Director awake). Test digits on Tablet 01 in `org.fossify.filemanager`'s search box (its Chrome is disabled; Settings search lands on the `io.zenzy.applock` app lock: never type digits into it).
- Church tablets: 30 fleet (`#01`-`#30`) plus the Director (`#00`) = 31. There is no `#31`: never add a "Tablet 31" card (`node tool/remote-hands.mjs list` in `C:\dev\SongAlert` is the roster).
- A window screenshot of the fork (fastctl `get_screenshot`) shows a device tab empty: grab real screen pixels.
- A force-killed fork leaves its scrcpy running: kill scrcpy too before a relaunch, or the next open adopts the old window.
- A device at one fixed address needs no finder script: give `droid-open.sh` `tcp:<host:port>` as the finder (Casita TV). `*.sh` stays LF (`.gitattributes`).
- A TV entry carries `--no-audio --no-power-on`: the card never wakes the TV and never takes its sound. Casita TV is a care-home bedroom TV: look only, never click its picture, never share a screenshot of it.
- scrcpy resizes its own window when its first picture arrives or the device turns: `_sync()` compares the real window rect every tick (`_moved`), never only the last rect it asked for (else a 501x282 picture in the corner).
- A device tab whose scrcpy ends by itself reopens by itself twice (`_dropped`, message "<name> disconnected. Trying again (1 of 2)..."), then shows "Try again". Test it by killing that tab's scrcpy. Church tablets reopen faster: `church-tablet.sh` keeps its own ssh tunnel and reopens scrcpy on it (~2.7 s, Tablet 01, 12/03/2026; exit 0 = window closed = done, else reopen, 5 quick drops = give up), and the tab waits up to `device.timeout` (60 s) for that window while the launcher lives (`_procAlive`). It keeps the last good IP:port in `%TEMP%\rd-church-NN.addr` and tries it before the relay call. The Casita TV's encoder throws `IllegalStateException` on a fast reopen; scrcpy 4.1 usually recovers at `-m1280`.
- **Why the Director moved its adb port (found 12/19/2026):** its "Default USB configuration" was MTP, so every unlock set USB to `mtp` and every lock set it back to none, and each USB change restarts adbd (new pid, new port, scrcpy drops). Fixed on the tablet with `svc usb setScreenUnlockedFunctions` (blank = off) + `svc usb setFunctions` (blank = charging). If drops on lock/unlock come back, check logcat for `UsbDeviceManager: Setting USB config to` first.
- The Director moves its adb port on every unlock (41591 -> 33105, 12/03/2026) and never answers mDNS. After a drop `church-tablet.sh` asks fleet tablets over mDNS (`android/church-mdns.ps1`, ONE ssh call, ~1.5 s; never split it, each ssh + PowerShell start costs ~1.4 s). The Director falls back to the relay (~17 s, mostly a cold-start retry; `warm()` pre-wakes it, `%TEMP%\rd-church-00.nomdns` marks it). `church-mdns.ps1` stays ASCII, no BOM, LF (sed'ed into `-EncodedCommand`).
- Tablet 01 port move heals in ~6.5-7 s drop-to-picture (12/03/2026). The rest is the tablet: adbd back + mDNS answer 2.6-4.8 s, scrcpy start to picture ~2.3 s. Rejected: the shared-5353 mDNS variant (heard nothing); a 4000-port/600 ms TCP sweep (misses open ports); a full-range sweep for the Director (~10-11 s, ~28k SYNs on church Wi-Fi); an ssh ControlMaster tunnel (Git Bash ssh cannot run commands over it, `-O forward/cancel` took 60-660 ms while video flowed, a hard-killed tab leaves it holding the port).
- Port-move test, Tablet 01 only, never the Director: `adb -s 127.0.0.1:15501 shell 'nohup sh -c "sleep 1; settings put global adb_wifi_enabled 0; sleep 3; settings put global adb_wifi_enabled 1" >/dev/null 2>&1 &'`. Never run two `remote-hands.mjs` calls at once (relay 503).
- Android cards show no online dot (no real status yet) and their menu says plain "Connect": no id, no name.
- `flutter build ... | tail` exits 0 on a failed build: read the output for `Build process failed` and check the time of `build/windows/x64/runner/Release/data/app.so`.
- Never leave the fork topmost while opening a device tab: the new scrcpy window lands behind it.
- A screen-pixel shot of the fork shows whatever window covers it: confirm the shot shows the fork before clicking.
- A scrcpy whose parent is PhoneHub is Filip's own: never kill it.

- `church-tablet.sh` keeps the tablet's serial with its address (`rd-church-NN.addr`: IP, port, serial) and compares it after every connect: the router can give an address to another tablet. Test: `tests/android/church-tablet-test.sh` (12/31/2026).

## Seats (NUC) traps
- RDP sessions are keyed per session id in `insert_session` (`src/flutter.rs`), never by peer id: keyed by peer id, a 2nd seat (Casier after Secretar) joined the 1st seat's session and never connected.
- Do not `SetParent` mstsc.exe itself (rejected: connection bar, focus, fullscreen break). Seat tabs use `rdp-view/` (RDP ActiveX host).
- Do not touch Filip's own mstsc windows.
- Do not log off casier/secretar sessions you did not create; never log off NUC session id 1.
- Do not call `Ocx.Disconnect()` in SeatHost (NUC side).
- Do not remove the hidden-tunnel work in `320edf095`; the tab view rides that tunnel.
- Do not name a WinForms method `Handle` (shadows `Control.Handle`).
- Do not reuse `set_rdp_window_title` for rdp-view (it renames the child's windows).
- rdp-view must be an owned popup (`WS_POPUP` + `GWLP_HWNDPARENT`), never a child window: Flutter's swap chain paints over child windows.
- Both seats share NUC peer `190681964`: port-forward tabs (and their `pf_` Get tags) are keyed by seat (`tabKey` = `seat:<id>`), never by peer id, or the second seat is dropped as "port forward exists".
- A seat's login goes through the NUC card's own `rdp_username` and `rdp_password`, which the tunnel reads seconds later. `SeatLogins` (`church_power.dart`) opens seats one at a time, waits for the tab's "started" (`kWindowSeatStarted`), then gives the NUC card its own login back (12/31/2026).
- A connected seat tab closes by itself only on reasons 1, 2, 11 and 12 (signed out or closed on the PC; seen in `rdp-view.log`). Any other end shows why (`SeatRdpSession.endedText`).
- `rdp-closed` must close the tunnel tab by its seat key (`FFI.onRdpClosed`), never `closeConnection(peerId)`: else the tab stays and the next open is dropped as "exists". Always test open, close, open again: a fork restart hides this once.
- `rustDeskWinManager` is main-isolate only: a seat double-clicked in a tab window forwards `kWindowConnect` to main, which runs `connect()` there.
- Secretar's tab is a fixed **seat look** (`SeatLook` in `rdp-view/Program.cs`): 1920x1080 at 125% like her seat and laptop, shrunk to fit the tab, never resized to it. A smaller session pushes her icons off the grid and her icon sync carries the shuffle to her laptop. rdp-view is not built by release.sh: `dotnet build -c Release` in `rdp-view/`, then copy to `C:\Program Files\RustDesk` (elevated; rename the running exe to `.old-running` first), the staging copy and `flutter/build/.../Release`.
