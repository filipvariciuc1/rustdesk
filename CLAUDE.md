# rustdesk-power

Filip's RustDesk fork, branch `power-buttons`: the RustDesk on his PC and phone, with church PC cards, power buttons, Android device tabs and
seat tabs. **This repository is public: never write a PIN, password, token or private detail into a file, a log or a commit.**

- Tabs and cards: `flutter/lib/desktop/pages/` (`computers_tab.dart`, `android_tab.dart`), `flutter/lib/common/` (`church_sync.dart`,
  `church_android.dart`). Rust: `src/`. Scripts for device tabs: `android/`. Seat tabs: `rdp-view/`. Sync hub (Cloudflare Worker + D1):
  `church-sync-hub/`.
- **Every commit, merge or pull on `power-buttons` releases by itself**: a git hook runs `./release.sh`, which builds what changed and installs it
  on his PC and phone. Commit only what may go live. While files are edited and not committed, or the folder is on another branch, it waits,
  so finish or commit yours. To try a change on his devices before a commit, run `./release.sh --with-edits` in the background.
  Result: `.git/release-state` and the log named in `C:/Users/Filip/.claude/logs-safe-to-delete/rustdesk-power/release/latest.txt`.
- Lost hooks or fresh clone: `./release.sh --setup`. Tests of the release scripts: `tests/release/`. How to switch it off: `docs/notes.md`.
- Build by hand, in `flutter/`: `PATH=/c/dev/tools/flutter-rustdesk/bin:$PATH flutter build windows --release`. Flutter **3.24.5 only**, never the
  one on PATH. Never run `flutter_rust_bridge_codegen`. A running fork locks the build folder: the notes say how to free it.
- Dev runs need `CHURCH_DEV=1`, or `CHURCH_TEST_ANDROID=<device id>` to open that device's tab. Without it, a dev build starts the installed app
  and quits, so you would be looking at the old version.
- **Why something is the way it is: `grep -n <word> docs/notes.md | cut -c1-900`** (long, never read it whole). Do that before you change sync, the
  phone build, device tabs (scrcpy), the PIN pad, church tablets and their adb ports, or seats (NUC, RDP).

## Cannot be undone, and no test stops you

- Let `release.sh` do the installing: it waits while a remote session is open or the phone app is on screen. Never force an install over one.
- Phone app `church.maranatharo.rustdesk`: `adb install -r` only, never uninstall, never clear data. Its version number only goes up.
- Never kill the RustDesk service (`C:\Program Files\RustDesk\RustDesk.exe`). Close the window with `CloseMainWindow()`.
- Never commit `flutter/pubspec.lock`, bridge files, jniLibs, `key.properties`, `church.jks`, `church-sync-hub/.wrangler/` or the applicationId and
  label edits. The signing key and the PIN live in the vault only.
- Never sync `hash`, passwords, `rdp_*`, `os-*`, `_opt` or `access_token`. Never write to the RustDesk address book (`POST /api/ab` overwrites all
  of it). Sync tests use the card `192.168.0.3` only.
- Sync hub stays on the free plan: never Cloudflare KV, never a paid plan.
- The Director (`00`) is a tablet in live use, the Casita TV is in someone's bedroom: look only, never click their picture. Never share a
  screenshot of the TV. The S24 is his wife's phone: never open it for a test. Port tests only on Tablet 01.
- Tablet 01: its Settings search lands on an app lock, never type digits into it. One `remote-hands.mjs` call at a time.
- PIN pad: never retry a failed PIN in a loop, never auto-unlock a tab that is not in front.
- Never `adb kill-server`, never scrcpy's own `adb.exe`: it drops the relay. Never scrcpy a church tablet over `remote-hands.mjs bridge` (monthly
  data cap). Never edit `C:\dev\SongAlert\tool\scrcpy-church.sh`. No `uiautomator dump` or `monkey` on the OnePlus.
- Seats: never log off a casier or secretar session you did not create, never NUC session 1, never touch Filip's own mstsc windows.
- Never kill a scrcpy whose parent is PhoneHub: it is Filip's own.

## What looks like it worked and did not

- `flutter build ... | tail` exits 0 on a failed build: look for `Build process failed` and the time of `data/app.so`.
- `release.sh` does not build `rdp-view/`: build it with `dotnet build -c Release` and copy it by hand (places in the notes).
- The phone's `librustdesk.so` is a prebuilt: a Rust-only change reaches the PC only.
- A window screenshot shows a device tab empty: take real screen pixels, and check the shot shows the fork before you click.
- The fork ignores posted clicks. The Bash tool sees a shadow of AppData: read and write `church-android.json` with PowerShell only.
- A force-killed fork leaves its scrcpy running, and the next open adopts the old window: kill that one too.
- `droid-pin.sh` worked only if its last line is `OK`. For seat tabs always test open, close, open again.
- A phone with its screen off does not sync.

## Design rules

- A device tab and `rdp-view` are owned popup windows: never `SetParent` them or mstsc, never make them child windows.
- RDP sessions, tunnel tabs and `rdp-closed` are keyed by seat, never by peer id. Secretar's seat keeps its fixed 1920x1080 at 125%.
- Church tablets: 30 plus the Director, there is no Tablet 31. Their cards run `android/church-tablet.sh NN`.
- Never call `Ocx.Disconnect()` in SeatHost, never remove the hidden-tunnel work of `320edf095`: the tab view rides on it.
- Android devices never appear as fake peers in Favorites. A TV card never wakes the TV or takes its sound.

## Code habits

- Most Dart files and `windows/runner/main.cpp` are CRLF: use a CRLF-aware edit. `*.sh` and `church-mdns.ps1` stay LF, the second one ASCII with
  no BOM.
- Commit by pathspec. Before a push, `git ls-remote origin refs/heads/power-buttons` must be the parent of your new commit.
