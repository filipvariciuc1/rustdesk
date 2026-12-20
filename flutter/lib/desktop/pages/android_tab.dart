// An Android device card (phone, tablet) shows its live screen inside a tab of
// the remote window, like the seat tabs.
//
// The picture is scrcpy's own window. The device's command (see
// common/church_android.dart) starts scrcpy with a known window title; this
// tab finds that window, strips its border, makes the tab window its owner
// (so it stays above the tab and follows minimize), and keeps it on top of the
// tab's page: same place, same size, hidden when the tab is not showing or
// a dialog or menu is open in the window (an owned popup sits above them).
//
// It is an owned popup, never a child window: Flutter paints over children.
//
// The session lives here, not in the page's State: tab pages can be disposed
// on tab switch.
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:bot_toast/bot_toast.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:win32/win32.dart' as win32;

import '../../common.dart';
import '../../common/church_android.dart';

const kAndroidTabPrefix = 'android:';

bool isAndroidTabKey(String key) => key.startsWith(kAndroidTabPrefix);

class AndroidSession {
  static final Map<String, AndroidSession> all = {};
  static final Map<int, int> _hwndByWindow = {};

  final String key;
  final AndroidDevice device;
  final int windowId;
  final bool Function() selected;
  final viewKey = GlobalKey();

  /// opening, shown, failed.
  final phase = 'opening'.obs;

  /// What to tell the person when it failed.
  final why = ''.obs;

  /// Shown while it opens again by itself after a drop; empty on a first open.
  final note = ''.obs;

  String get name => device.name;

  static const _maxRetries = 2;
  int _retries = 0; // drops in a row it already reopened after
  DateTime? _shownAt;

  int _tab = 0; // the tab window
  int _view = 0; // its Flutter view (client coords of the page)
  int _hwnd = 0; // the scrcpy window
  int _gen = 0; // bumps on retry and close: an older start gives up
  bool _closed = false;
  bool _shown = false;
  String _lastRect = '';
  Process? _proc;
  bool _procAlive = false; // _proc has not ended yet
  Timer? _tick;

  /// The PIN pad panel. A lock screen's PIN pad is FLAG_SECURE: scrcpy shows
  /// it black, so the fork draws its own pad and sends each press as a key
  /// event (android/droid-pin.sh). The PIN is never kept: only a dot count.
  final padOpen = false.obs;
  final padDots = 0.obs;
  final padNote = ''.obs;
  final padError = false.obs;
  final padBusy = false.obs;
  final List<String> _padQueue = [];
  bool _padSending = false;

  /// The app in front is FLAG_SECURE (Disney+ on the Casita TV, 12/11/2026):
  /// the picture is black by the app's choice, and the bar says so.
  final secure = false.obs;
  Timer? _secureTick;
  bool _secureBusy = false;

  /// The lock screen shows; the bar says so. With a saved PIN
  /// (device.pinVault) the tab types it by itself, once per lock, and only
  /// while this window is in front, so a tab left open never keeps the
  /// device awake. A wrong PIN is never tried twice (lockout).
  final locked = false.obs;
  final lockNote = ''.obs;
  bool _autoTried = false;

  AndroidSession._(this.key, this.device, this.windowId, this.selected);

  static AndroidSession open(String key, AndroidDevice device,
      {required int windowId, required bool Function() selected}) {
    final old = all[key];
    if (old != null) return old;
    final s = AndroidSession._(key, device, windowId, selected);
    all[key] = s;
    s._start();
    return s;
  }

  void retry() {
    if (_closed || phase.value != 'failed') return;
    _retries = 0;
    note.value = '';
    _start();
  }

  Future<void> _start() async {
    final gen = ++_gen;
    bool stale() => _closed || gen != _gen;
    phase.value = 'opening';
    why.value = '';
    _tab = await _windowHwnd();
    if (stale()) return;
    if (_tab == 0) return _fail('Could not find the RustDesk window.');
    final cls = 'FLUTTERVIEW'.toNativeUtf16();
    _view = win32.FindWindowEx(_tab, 0, cls, nullptr);
    calloc.free(cls);
    if (_view == 0) _view = _tab;

    // A window left over from before (same title) is taken as it is.
    var hwnd = _find();
    if (hwnd == 0 && _procAlive) {
      // After a drop the launcher may still be up: a church tablet's
      // (church-tablet.sh) reopens scrcpy on the same tunnel in about a
      // second, or finds adb's new port first (the Director moves it on
      // every unlock). Wait for that window instead of starting it all again.
      final end = DateTime.now().add(Duration(seconds: device.timeout));
      while (hwnd == 0 && _procAlive && DateTime.now().isBefore(end)) {
        await Future.delayed(const Duration(milliseconds: 100));
        if (stale()) return;
        hwnd = _find();
      }
      if (hwnd == 0) _proc?.kill();
    }
    if (hwnd == 0) {
      final log = File('${Directory.systemTemp.path}\\rd-${device.id}.log');
      try {
        if (log.existsSync()) log.deleteSync();
      } catch (_) {}
      final Process proc;
      try {
        // conhost --headless: no console window for bash, adb or scrcpy.
        proc = await Process.start(
            'conhost.exe', ['--headless', ...device.command],
            environment: {'DROID_LOG': log.path});
      } catch (e) {
        if (!stale()) _fail('Could not start it: $e');
        return;
      }
      _proc = proc;
      _procAlive = true;
      proc.stdout.drain<void>().catchError((_) {});
      proc.stderr.drain<void>().catchError((_) {});
      var exited = false;
      proc.exitCode.then((_) {
        exited = true;
        if (identical(_proc, proc)) _procAlive = false;
      });
      final end = DateTime.now().add(Duration(seconds: device.timeout));
      while (hwnd == 0) {
        await Future.delayed(const Duration(milliseconds: 100));
        hwnd = _find();
        if (hwnd != 0) break;
        if (exited) {
          if (!stale()) _fail(_logTail(log));
          return;
        }
        if (DateTime.now().isAfter(end)) {
          proc.kill();
          if (!stale()) {
            _fail('$name did not answer in ${device.timeout} seconds.');
          }
          return;
        }
      }
    }
    // scrcpy makes its window hidden and shows it with the first picture.
    // Restyling or owning it before that can crash scrcpy (divide by zero,
    // exit 0xC0000094: the Casita TV, 12/11/2026, 2 opens in 3), so wait for
    // the picture. A window this tab already restyled (WS_POPUP) is taken as
    // it is; one that dies while waiting is a drop (_sync sees it).
    final firstFrame = DateTime.now().add(Duration(seconds: device.timeout));
    while (!stale() &&
        win32.IsWindow(hwnd) != 0 &&
        win32.IsWindowVisible(hwnd) == 0 &&
        (win32.GetWindowLongPtr(hwnd, -16 /* GWL_STYLE */) & 0x80000000) ==
            0) {
      if (DateTime.now().isAfter(firstFrame)) {
        _closeWindow(hwnd);
        _fail('$name sent no picture in ${device.timeout} seconds.');
        return;
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }
    if (stale()) {
      // Closed while it was still opening: the window goes too.
      _closeWindow(hwnd);
      return;
    }
    _hwnd = hwnd;
    win32.ShowWindow(hwnd, 0 /* SW_HIDE */);
    // WS_POPUP | WS_CLIPCHILDREN: no border, no title bar.
    win32.SetWindowLongPtr(hwnd, -16 /* GWL_STYLE */, 0x82000000);
    // WS_EX_TOOLWINDOW: no taskbar button of its own.
    win32.SetWindowLongPtr(hwnd, -20 /* GWL_EXSTYLE */,
        win32.GetWindowLongPtr(hwnd, -20) | 0x80);
    win32.SetWindowLongPtr(hwnd, -8 /* GWLP_HWNDPARENT: the owner */, _tab);
    _shown = false;
    _lastRect = '';
    phase.value = 'shown';
    _shownAt = DateTime.now();
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(milliseconds: 16), (_) => _sync());
    _secureStop();
    if (hasPad) {
      _secureTick = Timer.periodic(
          const Duration(seconds: 5), (_) => _secureCheck());
      _secureCheck();
    }
  }

  void _secureStop() {
    _secureTick?.cancel();
    _secureTick = null;
    secure.value = false;
    locked.value = false;
    lockNote.value = '';
  }

  bool get _inFront {
    final fg = win32.GetForegroundWindow();
    return fg != 0 && (fg == _tab || fg == _hwnd);
  }

  /// Types the saved PIN (droid-pin.sh unlock). The PIN never passes
  /// through here: the script reads it from the vault itself.
  Future<void> _autoUnlock() async {
    _autoTried = true;
    lockNote.value = 'Locked. Unlocking with your saved PIN...';
    final last =
        await _runPin(['unlock', device.pinVault!, ..._padSerials], 'unlock');
    if (_closed) return;
    if (last == 'OK' || last.startsWith('OK ')) {
      locked.value = false;
      lockNote.value = '';
      return;
    }
    lockNote.value = last.isEmpty
        ? 'Could not unlock it. Type the PIN on the pad.'
        : last;
    padNote.value = lockNote.value;
    padError.value = true;
    padOpen.value = true;
  }

  /// Asks the device whether its window in front is FLAG_SECURE. Only while
  /// this tab shows; one adb call (droid-pin.sh secure).
  Future<void> _secureCheck() async {
    if (_secureBusy || _closed || phase.value != 'shown') return;
    try {
      if (!selected()) return;
    } catch (_) {
      return;
    }
    _secureBusy = true;
    final last = await _runPin(['secure', ..._padSerials], 'secure');
    _secureBusy = false;
    if (_secureTick == null) return; // stopped meanwhile
    if (last == 'OK locked') {
      secure.value = false;
      locked.value = true;
      final auto = device.pinVault != null &&
          !_autoTried &&
          !padBusy.value &&
          !_padSending &&
          _inFront;
      if (auto) {
        _secureBusy = true;
        await _autoUnlock();
        _secureBusy = false;
      } else if (!_autoTried) {
        lockNote.value = 'Locked. Open the PIN pad to unlock it.';
      }
      return;
    }
    if (last == 'OK secure' || last == 'OK') {
      secure.value = last == 'OK secure';
      locked.value = false;
      lockNote.value = '';
      _autoTried = false; // unlocked: the next lock gets one try again
    } // anything else (no answer): keep what it was
  }

  int _find() {
    final p = device.title.toNativeUtf16();
    try {
      return win32.FindWindow(nullptr, p);
    } finally {
      calloc.free(p);
    }
  }

  String _logTail(File log) {
    try {
      final lines = log
          .readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isNotEmpty) {
        return lines.skip(lines.length > 2 ? lines.length - 2 : 0).join('\n');
      }
    } catch (_) {}
    return 'Could not reach $name.';
  }

  void _fail(String reason) {
    debugPrint('[android $name] failed: $reason');
    _tick?.cancel();
    _tick = null;
    _secureStop();
    _hwnd = 0;
    why.value = reason;
    phase.value = 'failed';
  }

  /// scrcpy ended by itself: cable pulled, Wi-Fi gone, device off, or the
  /// device's video encoder stumbled (a TV does, right after a close). Opens
  /// it again by itself, [_maxRetries] times in a row at most, and says so;
  /// after that the person gets the reason and a "Try again" button.
  void _dropped() {
    final at = _shownAt;
    if (at != null &&
        DateTime.now().difference(at) > const Duration(seconds: 15)) {
      _retries = 0; // it had been working: this is a new drop, not a loop
    }
    if (_retries >= _maxRetries) {
      _retries = 0;
      if (_procAlive) _proc?.kill();
      _fail('$name disconnected.');
      return;
    }
    _retries++;
    debugPrint('[android $name] dropped, retry $_retries of $_maxRetries');
    _tick?.cancel();
    _tick = null;
    _secureStop();
    _hwnd = 0;
    _shown = false;
    final gen = ++_gen;
    note.value =
        '$name disconnected. Trying again ($_retries of $_maxRetries)...';
    phase.value = 'opening';
    // A launcher that only ran scrcpy ends with it, within a moment. One
    // still up 0.3 s later reopens by itself (church-tablet.sh): look for
    // its window now. Else give the device 2 s before starting it all again.
    Future.delayed(const Duration(milliseconds: 300), () {
      if (_closed || gen != _gen) return;
      if (_procAlive) {
        _start();
        return;
      }
      Future.delayed(const Duration(milliseconds: 1700), () {
        if (!_closed && gen == _gen) _start();
      });
    });
  }

  /// scrcpy resizes its own window when its first picture arrives or the
  /// device turns: true when the window is not where the tab put it.
  bool _moved(int x, int y, int w, int h) {
    final rc = calloc<win32.RECT>();
    try {
      if (win32.GetWindowRect(_hwnd, rc) == 0) return false;
      return rc.ref.left != x ||
          rc.ref.top != y ||
          rc.ref.right - rc.ref.left != w ||
          rc.ref.bottom - rc.ref.top != h;
    } finally {
      calloc.free(rc);
    }
  }

  /// True while a dialog or menu is open in this window. The scrcpy window
  /// is an owned popup and would sit above it: the close confirm ("Disconnect
  /// all devices?") could not be clicked, 12/11/2026. So it hides meanwhile.
  bool _covered(BuildContext ctx, RenderBox box) {
    // A Navigator dialog or popup menu (showDialog, showMenu, tab list menu).
    if (ModalRoute.of(ctx)?.isCurrent == false) return true;
    // A tab right-click menu (BotToast attached widget: it has no barrier).
    if (BotToast.cacheCancelFunc[BotToast.attachedKey]?.isNotEmpty == true) {
      return true;
    }
    // Anything else drawn over the page, e.g. OverlayDialogManager dialogs
    // (msgboxes, the close confirm) and their mask: the page's middle no
    // longer hit-tests to the page.
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hit,
        box.localToGlobal(box.size.center(Offset.zero)), View.of(ctx).viewId);
    return !hit.path.any((e) => identical(e.target, box));
  }

  /// Keeps the scrcpy window on top of the tab's page, or hidden.
  void _sync() {
    if (win32.IsWindow(_hwnd) == 0) {
      _dropped();
      return;
    }
    final ctx = viewKey.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    var visible = false;
    try {
      visible = selected() &&
          box != null &&
          box.attached &&
          box.hasSize &&
          win32.IsWindowVisible(_tab) != 0 &&
          win32.IsIconic(_tab) == 0 &&
          !_covered(ctx!, box);
    } catch (_) {}
    if (!visible) {
      if (_shown) {
        win32.ShowWindow(_hwnd, 0 /* SW_HIDE */);
        _shown = false;
      }
      return;
    }
    final dpr = View.of(ctx!).devicePixelRatio;
    final o = box!.localToGlobal(Offset.zero);
    final pt = calloc<win32.POINT>();
    pt.ref.x = (o.dx * dpr).round();
    pt.ref.y = (o.dy * dpr).round();
    win32.ClientToScreen(_view, pt);
    final x = pt.ref.x, y = pt.ref.y;
    calloc.free(pt);
    final w = (box.size.width * dpr).round();
    final h = (box.size.height * dpr).round();
    final r = '$x $y $w $h';
    if (!_shown) {
      // Put it right above the tab window, not above everything else.
      final above = win32.GetWindow(_tab, 3 /* GW_HWNDPREV */);
      final keepZ = above == _hwnd;
      // NOACTIVATE | FRAMECHANGED | SHOWWINDOW (| NOZORDER)
      win32.SetWindowPos(
          _hwnd, keepZ ? 0 : above, x, y, w, h, keepZ ? 0x0074 : 0x0070);
      _shown = true;
      _lastRect = r;
    } else if (r != _lastRect || _moved(x, y, w, h)) {
      // NOZORDER | NOACTIVATE
      win32.SetWindowPos(_hwnd, 0, x, y, w, h, 0x0014);
      _lastRect = r;
    }
  }

  /// The tab window's HWND: give it a unique title for a moment and look it
  /// up. Adding the tab also sets the title, so the marker is set again for up
  /// to 3 rounds.
  Future<int> _windowHwnd() async {
    final cached = _hwndByWindow[windowId];
    if (cached != null && win32.IsWindow(cached) != 0) return cached;
    final wc = WindowController.fromWindowId(windowId);
    final marker = 'droidview-${DateTime.now().microsecondsSinceEpoch}';
    var hwnd = 0;
    final p = marker.toNativeUtf16();
    try {
      for (var round = 0; round < 3 && hwnd == 0; round++) {
        await wc.setTitle(marker);
        for (var i = 0; i < 10 && hwnd == 0; i++) {
          hwnd = win32.FindWindow(nullptr, p);
          if (hwnd == 0) {
            await Future.delayed(const Duration(milliseconds: 50));
          }
        }
      }
    } finally {
      calloc.free(p);
    }
    var mine = false;
    try {
      mine = selected();
    } catch (_) {}
    await wc.setTitle(mine ? name : getWindowName());
    if (hwnd != 0) _hwndByWindow[windowId] = hwnd;
    return hwnd;
  }

  /// Asks the window to close; ends its program 2 s later if it is still up.
  void _closeWindow(int hwnd) {
    if (hwnd == 0 || win32.IsWindow(hwnd) == 0) return;
    win32.ShowWindow(hwnd, 0 /* SW_HIDE */);
    win32.PostMessage(hwnd, 0x0010 /* WM_CLOSE */, 0, 0);
    Future.delayed(const Duration(seconds: 2), () {
      if (win32.IsWindow(hwnd) == 0) return;
      final pid = calloc<Uint32>();
      win32.GetWindowThreadProcessId(hwnd, pid);
      final h = win32.OpenProcess(0x0001 /* PROCESS_TERMINATE */, 0, pid.value);
      calloc.free(pid);
      if (h != 0) {
        win32.TerminateProcess(h, 1);
        win32.CloseHandle(h);
      }
    });
  }

  /// adb serials to try, in order. A church tablet's tab forwards its adb to
  /// 127.0.0.1:(15500 + NN) (scrcpy-church.sh); other cards list theirs.
  List<String> get _padSerials {
    final c = device.command;
    for (var i = 0; i < c.length - 1; i++) {
      if (c[i].endsWith('church-tablet.sh')) {
        final n = int.tryParse(c[i + 1]);
        if (n != null) return ['127.0.0.1:${15500 + n}'];
      }
    }
    return device.serials;
  }

  /// droid-pin.sh sits next to the card's own script.
  String? get _padScript {
    for (final a in device.command) {
      if (a.endsWith('church-tablet.sh') || a.endsWith('droid-open.sh')) {
        return '${a.substring(0, a.lastIndexOf(RegExp(r'[\\/]')) + 1)}droid-pin.sh';
      }
    }
    return null;
  }

  bool get hasPad => _padScript != null;

  /// Runs droid-pin.sh; null when it worked, else what to tell the person.
  /// An "OK" last line means it worked (conhost --headless drops the exit
  /// code); words after "OK" go to [padNote].
  Future<String?> _padRun(List<String> args) async {
    if (_padScript == null) return 'This device has no PIN pad.';
    final last = await _runPin(args, 'pin');
    if (last == 'OK' || last.startsWith('OK ')) {
      final words = last.substring(2).trim();
      if (words.isNotEmpty) padNote.value = words;
      return null;
    }
    return last.isEmpty ? 'It did not answer. Try again.' : last;
  }

  /// Runs droid-pin.sh with [args]; its last output line, or what went wrong.
  /// [tag] names its log, so the pad and the secure check never share one.
  Future<String> _runPin(List<String> args, String tag) async {
    final script = _padScript;
    if (script == null) return '';
    final first = device.command.first;
    final bash = first.toLowerCase().endsWith('bash.exe') ? first : 'bash.exe';
    final log = File('${Directory.systemTemp.path}\\rd-$tag-${device.id}.log');
    try {
      if (log.existsSync()) log.deleteSync();
    } catch (_) {}
    try {
      final p = await Process.start(
          'conhost.exe', ['--headless', bash, script, ...args],
          environment: {'DROID_LOG': log.path});
      p.stdout.drain<void>().catchError((_) {});
      p.stderr.drain<void>().catchError((_) {});
      await p.exitCode.timeout(const Duration(seconds: 20), onTimeout: () {
        p.kill();
        return -1;
      });
    } catch (e) {
      return 'Could not send: $e';
    }
    var last = '';
    try {
      final lines = log
          .readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isNotEmpty) last = lines.last;
    } catch (_) {}
    return last;
  }

  /// Wakes the device and swipes up to its lock screen's PIN pad.
  Future<void> padShow() async {
    if (padBusy.value) return;
    padBusy.value = true;
    padError.value = false;
    padNote.value = 'Waking it up...';
    padDots.value = 0;
    final err = await _padRun(['show', ..._padSerials]);
    padBusy.value = false;
    if (err != null) {
      padNote.value = err;
      padError.value = true;
    }
  }

  /// One press: 0-9, del or ok. Presses queue up and go out in order.
  void padPress(String k) {
    if (k == 'del') {
      if (padDots.value > 0) padDots.value--;
    } else if (k == 'ok') {
      padDots.value = 0;
    } else {
      padDots.value++;
    }
    _padQueue.add(k);
    _padDrain();
  }

  Future<void> _padDrain() async {
    if (_padSending) return;
    _padSending = true;
    while (_padQueue.isNotEmpty && !_closed) {
      final keys = List.of(_padQueue);
      _padQueue.clear();
      final err = await _padRun(['keys', ...keys, '--', ..._padSerials]);
      if (err != null) {
        _padQueue.clear();
        padDots.value = 0;
        padNote.value = err;
        padError.value = true;
        break;
      }
      if (padError.value) {
        padError.value = false;
        padNote.value = '';
      }
    }
    _padSending = false;
  }

  void padToggle() {
    padOpen.value = !padOpen.value;
    padDots.value = 0;
    padNote.value = '';
    padError.value = false;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _gen++;
    all.remove(key);
    _tick?.cancel();
    _tick = null;
    _secureStop();
    final proc = _proc;
    if (_hwnd != 0) {
      _closeWindow(_hwnd);
      _hwnd = 0;
      // scrcpy gone = bash gone = conhost gone. If not, end it.
      Future.delayed(const Duration(seconds: 4), () => proc?.kill());
    } else {
      // Still opening: stop the launcher; _start closes a late window.
      proc?.kill();
    }
  }
}

class AndroidTabView extends StatelessWidget {
  final AndroidSession session;

  const AndroidTabView({Key? key, required this.session}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    // The picture (scrcpy's window) sits over the viewKey box only, so the
    // bar and the pad live outside it: the box shrinks when the pad opens.
    return Obx(() {
      final shown = session.phase.value == 'shown' && session.hasPad;
      final pad = shown && session.padOpen.value;
      return Column(
        children: [
          if (shown) _bar(pad),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _picture()),
                if (pad) _AndroidPinPad(session: session),
              ],
            ),
          ),
        ],
      );
    });
  }

  Widget _bar(bool pad) {
    return Container(
      height: 32,
      color: const Color(0xFF252525),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(children: [
        Expanded(
          child: Obx(() {
            final text = session.lockNote.value.isNotEmpty
                ? session.lockNote.value
                : session.secure.value
                    ? 'The app on screen blocks copying, so the picture is black.'
                    : '';
            if (text.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            );
          }),
        ),
        TextButton.icon(
        onPressed: session.padToggle,
        style: TextButton.styleFrom(
          foregroundColor: pad ? Colors.white : Colors.white70,
          backgroundColor: pad ? const Color(0xFF3A3A3A) : null,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 26),
        ),
        icon: const Icon(Icons.dialpad, size: 16),
        label: const Text('PIN pad', style: TextStyle(fontSize: 13)),
        ),
      ]),
    );
  }

  Widget _picture() {
    return Container(
      key: session.viewKey,
      color: const Color(0xFF1E1E1E),
      alignment: Alignment.center,
      child: Obx(() {
        final phase = session.phase.value;
        const style = TextStyle(color: Colors.white70, fontSize: 14);
        if (phase == 'failed') {
          final why = session.why.value;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(why.isEmpty ? 'Could not open ${session.name}.' : why,
                  textAlign: TextAlign.center, style: style),
              const SizedBox(height: 14),
              TextButton(
                  onPressed: session.retry, child: const Text('Try again')),
            ],
          );
        }
        if (phase == 'shown') return const SizedBox.shrink();
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 3)),
            const SizedBox(height: 14),
            Text(
                session.note.value.isEmpty
                    ? 'Opening ${session.name}...'
                    : session.note.value,
                textAlign: TextAlign.center,
                style: style),
          ],
        );
      }),
    );
  }
}

/// A number pad laid out like Android's own lock screen pad. Each press goes
/// to the device as a key event; only dots show here, never the digits.
/// The PC keyboard works too: digits (top row or number pad), Backspace and
/// Enter, while the pad has focus (it takes it when it opens or is clicked).
class _AndroidPinPad extends StatefulWidget {
  final AndroidSession session;

  const _AndroidPinPad({required this.session});

  @override
  State<_AndroidPinPad> createState() => _AndroidPinPadState();
}

class _AndroidPinPadState extends State<_AndroidPinPad> {
  final _focus = FocusNode(debugLabel: 'pin pad');

  AndroidSession get session => widget.session;

  static const _keyW = 56.0, _keyH = 46.0, _gap = 8.0;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.delete) {
      session.padPress('del');
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      if (e is KeyDownEvent) session.padPress('ok');
      return KeyEventResult.handled;
    }
    final c = e.character;
    if (c != null && c.length == 1 && '0123456789'.contains(c)) {
      session.padPress(c);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _key(String k, Widget child) {
    return SizedBox(
      width: _keyW,
      height: _keyH,
      child: TextButton(
        onPressed: () => session.padPress(k),
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: const Color(0xFF353535),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: EdgeInsets.zero,
        ),
        child: child,
      ),
    );
  }

  Widget _digit(String d) =>
      _key(d, Text(d, style: const TextStyle(fontSize: 20)));

  Widget _row(List<Widget> keys) => Padding(
        padding: const EdgeInsets.only(bottom: _gap),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [keys[0], const SizedBox(width: _gap), keys[1],
            const SizedBox(width: _gap), keys[2]],
        ),
      );

  @override
  Widget build(BuildContext context) {
    const width = _keyW * 3 + _gap * 2 + 24;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
      onPointerDown: (_) => _focus.requestFocus(),
      child: Container(
      width: width,
      color: const Color(0xFF252525),
      // The buttons never take focus: Enter must mean OK, not "press the
      // button last clicked".
      child: ExcludeFocus(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Obx(() {
          final busy = session.padBusy.value;
          final note = session.padNote.value;
          final err = session.padError.value;
          final dots = session.padDots.value;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton(
                onPressed: busy ? null : session.padShow,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFF5A5A5A)),
                  minimumSize: const Size(0, 36),
                ),
                child: const Text('Open lock screen'),
              ),
              const SizedBox(height: 8),
              // Fixed height: the keys must not move when the note changes.
              SizedBox(
                height: 50,
                child: Text(
                  note.isNotEmpty
                      ? note
                      : 'The PIN screen shows black here, '
                          'but your presses still reach it.',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      color: err ? const Color(0xFFFF8A80) : Colors.white60),
                ),
              ),
              SizedBox(
                height: 34,
                child: Center(
                  child: Text(
                    '\u25CF' * dots,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 14, letterSpacing: 6),
                  ),
                ),
              ),
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _row([_digit('1'), _digit('2'), _digit('3')]),
                    _row([_digit('4'), _digit('5'), _digit('6')]),
                    _row([_digit('7'), _digit('8'), _digit('9')]),
                    _row([
                      Tooltip(
                          message: 'Delete',
                          child: _key('del',
                              const Icon(Icons.backspace_outlined, size: 20))),
                      _digit('0'),
                      _key('ok', const Text('OK', style: TextStyle(fontSize: 16))),
                    ]),
                  ],
                ),
              ),
            ],
          );
        }),
      ),
      ),
    ),
    ),
    );
  }
}
