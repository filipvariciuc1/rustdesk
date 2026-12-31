// Church PC power buttons (fork-only). Power ON only: the plug is never left
// off, so the PC's own power button keeps working as usual.
//
// Config, read fresh on every click. The first one found wins:
//   1. Windows: %APPDATA%\RustDesk\config\church-power.json (admin PC)
//      { "url": "https://...",
//        "key": "long random key the Worker checks (X-Church-Key header)",
//        "accessClientId": "...", "accessClientSecret": "...",  (optional
//            Cloudflare Access service token, CF-Access-Client-Id / -Secret)
//        "peers": { "<rustdesk id>": "" },  (the PCs with a power plug; a
//            plug id written here is not used, the Worker knows the plug)
//        "testCommand": "optional: Power off sends this instead of shutdown" }
//   2. Any platform: RustDesk local option "church-power", written by
//      "Import church PCs" (a CMS key traded once for a device token):
//      { "url": "...", "token": "...", "peers": { "<rustdesk id>": "" } }
//      Where 1 exists, only the "peers" of 2 count, on top of its own.
//
// Power on:  asks the Worker to switch the plug on (the Worker power-cycles it
//            if the plug is already on and the PC is off).
// Power off: desktop only. Shuts Windows down over a hidden terminal session.
//            The plug stays on.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../common.dart';
import '../consts.dart';
import 'formatter/id_formatter.dart';
import '../models/model.dart';
import '../models/platform_model.dart';
import '../models/terminal_model.dart';
import '../desktop/pages/computers_tab.dart';
import '../utils/multi_window_manager.dart';

class ChurchPowerConfig {
  final String url;
  final Map<String, String> headers;
  final Map<String, String> peers;
  final String? testCommand;
  ChurchPowerConfig(this.url, this.headers, this.peers, this.testCommand);
}

class _Cancelled implements Exception {}

/// One person's half of a shared PC (the NUC runs two seats). Its card has
/// its own id and opens RDP, through RustDesk, to [peer] as [user].
class ChurchSeat {
  final String id, peer, name, user;
  const ChurchSeat(this.id, this.peer, this.name, this.user);
}

/// Hands a seat's RDP login to the tunnel. The only way in is the real PC's
/// own settings, which the tunnel reads a few seconds after it starts. So the
/// seats open one at a time (else Casier's tab signs in as Secretar), and the
/// real PC gets its own login back afterwards.
class SeatLogins {
  final Future<String> Function(String id, String key) get;
  final Future<void> Function(String id, String key, String value) set;
  SeatLogins(this.get, this.set);

  static const _user = 'rdp_username', _pass = 'rdp_password';
  final _started = <String, Completer<void>>{};
  final _gone = <String>{};
  Future<void> _last = Future.value();

  /// The seat's viewer runs, or gave up, or its tab was closed: from here on
  /// nothing reads the login any more.
  void started(String seatId) {
    final read = _started.remove(seatId);
    if (read == null) {
      _gone.add(seatId); // its tab was closed while it waited for its turn
    } else {
      read.complete();
    }
  }

  /// Starts [tunnel] with the seat's login. [ctl] is the seat tab's port for
  /// rdp-view; without a tab (null) mstsc opens and nobody calls [started].
  Future<void> open(ChurchSeat s, String? ctl, Future<void> Function() tunnel) {
    _gone.remove(s.id);
    final job = _last.then((_) async {
      if (!_gone.remove(s.id)) await _open(s, ctl, tunnel);
    });
    _last = job.then((_) {}, onError: (_) {});
    return job;
  }

  Future<String> _seatUser(ChurchSeat s) async {
    final user = await get(s.id, _user);
    return user.isEmpty ? s.user : user;
  }

  Future<void> _open(
      ChurchSeat s, String? ctl, Future<void> Function() tunnel) async {
    var user = await get(s.peer, _user), pass = await get(s.peer, _pass);
    for (final seat in ChurchPower.seats.where((x) => x.peer == s.peer)) {
      // A seat's login on the PC itself was left by a run that was closed
      // half way (or by an older version): not the PC's own.
      if (user == await _seatUser(seat)) user = pass = '';
    }
    await set(s.peer, _user, await _seatUser(s));
    await set(s.peer, _pass, await get(s.id, _pass));
    if (ctl != null) await set(s.peer, 'rdp_view_ctl', ctl);
    final read = _started[s.id] = Completer<void>();
    try {
      await tunnel();
      // The tab itself gives up after 60 s.
      await read.future.timeout(Duration(seconds: ctl == null ? 20 : 65),
          onTimeout: () {});
    } finally {
      _started.remove(s.id);
      // Read once by the tunnel; one that never started must not leave it.
      if (ctl != null) await set(s.peer, 'rdp_view_ctl', '');
      await set(s.peer, _user, user);
      await set(s.peer, _pass, pass);
    }
  }
}

class ChurchPower {
  static const defaultUrl = 'https://church-power.hz-relay-mi5cp4r0.workers.dev';
  static const _opt = 'church-power';

  // ---------- Boot watch ----------
  // After Power on, the peer lists ask about online dots every few seconds
  // for a while, and a double-click on a card still shown offline connects
  // instead of asking to power on again (the PC is most likely booting).
  static const bootQueryInterval = Duration(seconds: 3);
  static const _bootWatch = Duration(minutes: 5);
  static final _bootSent = <String, DateTime>{};

  static void _markBooting(String peerId) =>
      _bootSent[_clean(peerId)] = DateTime.now();

  static bool _isBooting(String peerId) {
    final t = _bootSent[_clean(peerId)];
    return t != null && DateTime.now().difference(t) < _bootWatch;
  }

  static bool get watchingBoot {
    final now = DateTime.now();
    _bootSent.removeWhere((_, t) => now.difference(t) >= _bootWatch);
    return _bootSent.isNotEmpty;
  }

  static const seats = [
    ChurchSeat('nuc-casier', '190681964', 'Casier', r'PASTORAL-OFFICE\Casier'),
    ChurchSeat(
        'nuc-secretar', '190681964', 'Secretar', r'PASTORAL-OFFICE\Secretar'),
  ];

  static ChurchSeat? seatFor(String id) {
    final c = id.replaceAll(' ', '');
    for (final s in seats) {
      if (s.id == c) return s;
    }
    return null;
  }

  /// A seat card's real RustDesk id; any other id unchanged.
  static String realId(String id) =>
      seatFor(id)?.peer ?? id.replaceAll(' ', '');

  /// Seat cards are asked about as their real PC, so they show its online dot.
  static List<String> onlineQueryIds(Iterable<String> ids) =>
      ids
          // Android device cards are not RustDesk peers: never ask about them.
          .where((id) => !id.startsWith('android-'))
          .map(realId)
          .toSet()
          .toList(growable: false);

  /// Adds the seat cards to Favorites once, on Windows (RDP needs mstsc),
  /// when this device knows the PC they live on.
  static Future<void> ensureSeats() async {
    if (!Platform.isWindows) return;
    final favs = (await bind.mainGetFav()).toList();
    var added = false;
    for (final s in seats) {
      if (await bind.mainPeerExists(id: s.id)) continue;
      if (!await bind.mainPeerExists(id: s.peer)) continue;
      await bind.mainSetPeerOption(
          id: s.id, key: 'church_platform', value: 'Windows');
      await bind.mainSetPeerOption(id: s.id, key: 'rdp_username', value: s.user);
      await bind.mainSetPeerAlias(id: s.id, alias: s.name);
      if (!favs.contains(s.id)) favs.add(s.id);
      added = true;
    }
    if (!added) return;
    await bind.mainStoreFav(favs: favs);
    bind.mainLoadFavPeers();
    bind.mainLoadRecentPeers();
  }

  static final seatLogins = SeatLogins(
      (id, key) => bind.mainGetPeerOption(id: id, key: key),
      (id, key, value) =>
          bind.mainSetPeerOption(id: id, key: key, value: value));

  /// Main isolate: opens the seat's tab in the remote window (creating the
  /// window if needed) and returns the control port rdp-view should call, or
  /// 'open' when the seat's tab is already live, or null on failure.
  static Future<String?> openSeatTab(ChurchSeat s) async {
    final args = jsonEncode({'key': 'seat:${s.id}', 'name': s.name});
    var r = await rustDeskWinManager.call(
        WindowType.RemoteDesktop, kWindowOpenSeatTab, args);
    if (r.windowId == kInvalidWindowId) {
      await rustDeskWinManager.newRemoteDesktop(kComputersTabKey);
      for (var i = 0; i < 17; i++) {
        await Future.delayed(const Duration(milliseconds: 300));
        try {
          r = await rustDeskWinManager.call(
              WindowType.RemoteDesktop, kWindowOpenSeatTab, args);
        } catch (_) {
          continue;
        }
        if (r.result is String && (r.result as String).isNotEmpty) break;
      }
    }
    final port = r.result;
    return port is String && port.isNotEmpty ? port : null;
  }

  static String _clean(String id) => realId(id);

  static Map<String, dynamic>? _readFile() {
    if (!Platform.isWindows) return null;
    final appData = Platform.environment['APPDATA'];
    if (appData == null) return null;
    final f = File('$appData\\RustDesk\\config\\church-power.json');
    if (!f.existsSync()) return null;
    final j = jsonDecode(f.readAsStringSync());
    return j is Map<String, dynamic> ? j : null;
  }

  static Map<String, dynamic>? _readOption() {
    final s = bind.mainGetLocalOption(key: _opt);
    if (s.isEmpty) return null;
    final j = jsonDecode(s);
    return j is Map<String, dynamic> ? j : null;
  }

  static ChurchPowerConfig? _load() {
    try {
      final file = _readFile();
      final option = _readOption();
      final j = file ?? option;
      if (j == null) return null;
      final url = (j['url'] ?? '').toString().replaceAll(RegExp(r'/+$'), '');
      final headers = <String, String>{'Content-Type': 'application/json'};
      void header(String name, dynamic v) {
        final s = (v ?? '').toString();
        if (s.isNotEmpty) headers[name] = s;
      }

      header('X-Church-Key', j['key']);
      header('X-Church-Token', j['token']);
      header('CF-Access-Client-Id', j['accessClientId']);
      header('CF-Access-Client-Secret', j['accessClientSecret']);
      final peers = <String, String>{};
      // "Import church PCs" writes the option only: its PCs count here too.
      for (final from in [option, file]) {
        (from?['peers'] as Map? ?? {}).forEach((k, v) {
          peers[_clean(k.toString())] = (v ?? '').toString();
        });
      }
      final test = j['testCommand']?.toString();
      if (url.isEmpty || headers.length < 2) return null;
      return ChurchPowerConfig(
          url, headers, peers, (test == null || test.isEmpty) ? null : test);
    } catch (e) {
      debugPrint('[ChurchPower] bad config: $e');
      return null;
    }
  }

  /// Not null when this peer has a power plug (the text itself is not used).
  static String? plugFor(String peerId) => _load()?.peers[_clean(peerId)];

  /// Always names the PC, never the plug id of this device's own file: that id
  /// can be old (a plug that was moved to other gear), the Worker's is not.
  static Map<String, dynamic> onBody(String peerId) =>
      {'peer': _clean(peerId), 'on': true};

  // ---------- Worker calls ----------

  static Future<Map<String, dynamic>> _postTo(String url,
      Map<String, String> headers, Map<String, dynamic> body) async {
    try {
      final r = await http
          .post(Uri.parse(url), headers: headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));
      dynamic j;
      try {
        j = jsonDecode(r.body);
      } catch (_) {}
      final err = j is Map ? j['error'] : null;
      if (r.statusCode >= 300) {
        if (err != null) return {'error': err.toString()};
        return {'error': 'The power server refused this PC.'};
      }
      if (j is Map<String, dynamic>) return j;
      return {'error': 'The power server sent a bad answer.'};
    } on TimeoutException {
      return {'error': 'The power server did not answer. Check the internet.'};
    } catch (e) {
      return {'error': 'Could not reach the power server. Check the internet.'};
    }
  }

  static Future<Map<String, dynamic>> _post(
          ChurchPowerConfig c, String path, Map<String, dynamic> body) =>
      _postTo('${c.url}$path', c.headers, body);

  // ---------- UI helpers ----------

  static void _message(String title, String text) {
    gFFI.dialogManager.show((setState, close, context) => CustomAlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [dialogButton('OK', onPressed: close)],
          onSubmit: close,
          onCancel: close,
        ));
  }

  static Future<bool> _confirmOff(String name) async {
    final r = await gFFI.dialogManager.show<bool>(
        (setState, close, context) => CustomAlertDialog(
              title: Text('Power off $name?'),
              content: const Text(
                  'Windows will shut down. Unsaved work on that PC will be lost.'),
              actions: [
                dialogButton('Cancel',
                    onPressed: () => close(false), isOutline: true),
                dialogButton('Power off', onPressed: () => close(true)),
              ],
              onSubmit: () => close(true),
              onCancel: () => close(false),
            ));
    return r == true;
  }

  /// Shows a progress dialog. Returns its tag and a step-text notifier.
  static (String, ValueNotifier<String>) _progress(
      String title, void Function() onCancel) {
    final step = ValueNotifier<String>('Starting...');
    final tag = 'church-power-${DateTime.now().microsecondsSinceEpoch}';
    gFFI.dialogManager.show((setState, close, context) {
      cancel() {
        onCancel();
        close();
      }

      return CustomAlertDialog(
        title: Text(title),
        content: Row(children: [
          const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 16),
          Expanded(
              child: ValueListenableBuilder<String>(
                  valueListenable: step, builder: (_, v, __) => Text(v))),
        ]),
        actions: [dialogButton('Cancel', onPressed: cancel, isOutline: true)],
        onCancel: cancel,
      );
    }, tag: tag);
    return (tag, step);
  }

  // ---------- Power on ----------

  static Future<void> powerOn(String peerId, String name) async {
    final c = _load();
    final plug = c?.peers[_clean(peerId)];
    if (c == null || plug == null) {
      _message('Power on', 'This PC has no power plug set up.');
      return;
    }
    var cancelled = false;
    final (tag, step) = _progress('Power on $name', () => cancelled = true);
    step.value = 'Turning the plug on...';
    final r = await _post(c, '/api/switch', onBody(peerId));
    gFFI.dialogManager.dismissByTag(tag);
    if (cancelled) return;
    if (r['error'] != null) {
      _message('Power on $name', r['error'].toString());
    } else {
      _markBooting(peerId);
      showToast((r['message'] ?? 'Power is on. The PC will start.').toString(),
          timeout: const Duration(seconds: 5));
    }
  }

  // ---------- Double-click on a PC that is off ----------

  static String nameFor(String peerId) {
    final alias = bind.mainGetPeerOptionSync(id: peerId, key: 'alias');
    return alias.isEmpty ? formatID(peerId) : alias;
  }

  static Future<bool> askPowerOn(String name, {OverlayDialogManager? dm}) async {
    final r = await (dm ?? gFFI.dialogManager).show<bool>(
        (setState, close, context) => CustomAlertDialog(
              title: Text(name),
              content: const Text(
                  'Target device is offline or powered off. Power on?'),
              actions: [
                dialogButton('No',
                    onPressed: () => close(false), isOutline: true),
                dialogButton('Yes', onPressed: () => close(true)),
              ],
              onSubmit: () => close(true),
              onCancel: () => close(false),
            ));
    return r == true;
  }

  /// Ask "Power on?" instead of connecting? Not when the plug says that the PC
  /// runs: the online dot is then only late (just started, or its server is
  /// not answering), and the same card already shows "On".
  static bool asksPowerOn(
          {required bool online,
          required bool booting,
          required bool hasPlug,
          ChurchReading? reading}) =>
      !online && !booting && hasPlug && reading?.worker != 'running';

  /// Main window: double-click on an offline card. Returns false when this
  /// card has no plug, so the caller connects as usual.
  static bool onDoubleClick(String peerId, bool online, String name) {
    if (!asksPowerOn(
        online: online,
        booting: _isBooting(peerId),
        hasPlug: plugFor(peerId) != null,
        reading: ChurchWatts.readings.value[_clean(peerId)])) {
      return false;
    }
    () async {
      if (await askPowerOn(name)) await powerOn(peerId, name);
    }();
    return true;
  }

  /// Remote window: the connection failed because the PC is offline. Offers
  /// Power on, then shows the usual error box (with Retry) with the result.
  static bool onOfflineInSession(String peerId, String type, String text,
      OverlayDialogManager dm, void Function(String title, String text) box) {
    if (type != 'error' ||
        // "Remote desktop is offline", or the rendezvous server's
        // "Failed to connect: the target device is offline or does not exist."
        !text.toLowerCase().contains('offline') ||
        plugFor(peerId) == null) {
      return false;
    }
    () async {
      if (!await askPowerOn(nameFor(peerId), dm: dm)) {
        box('Connection Error', text);
        return;
      }
      final c = _load();
      final plug = c?.peers[_clean(peerId)];
      if (c == null || plug == null) {
        box('Power on', 'This PC has no power plug set up.');
        return;
      }
      final tag = dm.showLoading('Turning the plug on...', showCancel: false);
      final r = await _post(c, '/api/switch', onBody(peerId));
      dm.dismissByTag(tag);
      if (r['error'] == null) _markBooting(peerId);
      box('Power on',
          (r['error'] ?? r['message'] ?? 'Power is on. The PC will start.')
              .toString());
    }();
    return true;
  }

  // ---------- Power off (Windows shutdown only, plug stays on) ----------

  static Future<void> powerOff(String peerId, String name) async {
    final c = _load();
    if (c == null || c.peers[_clean(peerId)] == null) {
      _message('Power off', 'This PC has no power plug set up.');
      return;
    }
    if (!await _confirmOff(name)) return;

    var cancelled = false;
    final (tag, step) = _progress('Power off $name', () => cancelled = true);
    void check() {
      if (cancelled) throw _Cancelled();
    }

    try {
      final test = c.testCommand;
      step.value =
          test != null ? 'Sending the test command...' : 'Shutting down Windows...';
      final sent =
          await _runOnPeer(peerId, test ?? 'shutdown /s /f /t 0', check);
      gFFI.dialogManager.dismissByTag(tag);
      if (!sent) {
        _message('Power off $name', 'Could not reach that PC to shut it down.');
      } else if (test != null) {
        showToast('Test command sent.');
      } else {
        showToast('$name is shutting down.',
            timeout: const Duration(seconds: 5));
      }
    } on _Cancelled {
      // The user closed the dialog. Stop quietly.
    } catch (e) {
      gFFI.dialogManager.dismissByTag(tag);
      _message('Power off $name', e.toString());
    }
  }

  // ---------- Import church PCs (CMS key -> device token) ----------

  static Future<String> _deviceName() async {
    try {
      if (Platform.isAndroid) {
        final a = await DeviceInfoPlugin().androidInfo;
        return '${a.brand} ${a.model}';
      }
      return Platform.localHostname;
    } catch (_) {
      return Platform.operatingSystem;
    }
  }

  static Future<void> importChurchPCs() async {
    final ctrl = TextEditingController();
    final key = await gFFI.dialogManager.show<String>(
        (setState, close, context) {
      submit() {
        final k = ctrl.text.trim();
        if (k.isNotEmpty) close(k);
      }

      return CustomAlertDialog(
        title: const Text('Import church PCs'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Paste the key from the church CMS.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration:
                  const InputDecoration(labelText: 'Key from the church CMS'),
              onSubmitted: (_) => submit(),
            ),
          ],
        ),
        actions: [
          dialogButton('Cancel', onPressed: () => close(null), isOutline: true),
          dialogButton('Import', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: () => close(null),
      );
    });
    if (key == null || key.isEmpty) return;

    var cancelled = false;
    final (tag, step) =
        _progress('Import church PCs', () => cancelled = true);
    step.value = 'Checking the key...';
    final r = await _postTo(
        '$defaultUrl/api/invite/redeem',
        {'Content-Type': 'application/json'},
        {
          'key': key,
          'name': await _deviceName(),
          'platform': Platform.operatingSystem,
        });
    gFFI.dialogManager.dismissByTag(tag);
    if (cancelled) return;
    final token = (r['token'] ?? '').toString();
    if (r['error'] != null || token.isEmpty) {
      _message('Import church PCs',
          (r['error'] ?? 'The power server sent a bad answer.').toString());
      return;
    }

    final pcs = (r['pcs'] as List? ?? []).whereType<Map>().toList();
    Map<String, dynamic> old = {};
    try {
      old = _readOption() ?? {};
    } catch (_) {}
    final peers = <String, dynamic>{...(old['peers'] as Map? ?? {})};
    final favs = (await bind.mainGetFav()).toList();
    for (final pc in pcs) {
      final id = _clean((pc['id'] ?? '').toString());
      if (id.isEmpty) continue;
      if (pc['power'] == true) {
        peers[id] = '';
      } else {
        peers.remove(id); // its plug was taken away since the last import
      }
      // Without a platform the peer lists hide (and delete) the entry.
      await bind.mainSetPeerOption(
          id: id, key: 'church_platform', value: 'Windows');
      final name = (pc['name'] ?? '').toString();
      if (name.isNotEmpty &&
          bind.mainGetPeerOptionSync(id: id, key: 'alias').isEmpty) {
        await bind.mainSetPeerAlias(id: id, alias: name);
      }
      if (!favs.contains(id)) favs.add(id);
    }
    await bind.mainSetLocalOption(
        key: _opt,
        value: jsonEncode({'url': defaultUrl, 'token': token, 'peers': peers}));
    await bind.mainStoreFav(favs: favs);
    bind.mainLoadRecentPeers();
    bind.mainLoadFavPeers();
    await ensureSeats();
    showToast('Added ${pcs.length} church PCs.',
        timeout: const Duration(seconds: 5));
  }

  /// Opens a hidden terminal session to [peerId], sends [command], closes it.
  /// Uses the saved peer password. Returns false if the terminal never opened.
  static Future<bool> _runOnPeer(
      String peerId, String command, void Function() check) async {
    final ffi = FFI(null);
    // Sessions are shared per (peer, kind): with a Terminal window open to
    // this PC, this run joins that connection, never gets its own "ready",
    // and terminal 0 may be the window's. So use our own terminal id and ask
    // for it ourselves until it opens.
    const tid = 77;
    final model = TerminalModel(ffi, tid);
    var sent = false;
    // RustDesk saves one terminal id per PC and reattaches to that remote
    // shell. Clear it so this run gets its own fresh shell (not the one an
    // open Terminal window is using), then put the saved id back.
    const key = 'terminal-service-id';
    final savedService = bind.mainGetPeerOptionSync(id: peerId, key: key);
    bind.mainSetPeerOptionSync(id: peerId, key: key, value: '');
    try {
      ffi.start(peerId, isTerminal: true);
      ffi.registerTerminalModel(tid, model);
      final until = DateTime.now().add(const Duration(seconds: 30));
      var nextAsk = DateTime.now().add(const Duration(seconds: 2));
      while (!model.terminalOpened && DateTime.now().isBefore(until)) {
        await Future.delayed(const Duration(milliseconds: 300));
        check();
        if (!model.terminalOpened && DateTime.now().isAfter(nextAsk)) {
          nextAsk = DateTime.now().add(const Duration(seconds: 3));
          model.openTerminal().catchError((_) {});
        }
      }
      if (!model.terminalOpened) return false;
      // A fresh shell needs a moment to start; give it time to read and
      // run the line before the terminal is closed.
      await Future.delayed(const Duration(seconds: 3));
      await bind.sessionSendTerminalInput(
          sessionId: ffi.sessionId, terminalId: tid, data: '$command\r');
      sent = true;
      await Future.delayed(const Duration(seconds: 5));
      return true;
    } finally {
      try {
        await model.closeTerminal();
      } catch (_) {}
      try {
        ffi.unregisterTerminalModel(tid);
        await ffi.close();
      } catch (_) {}
      bind.mainSetPeerOptionSync(id: peerId, key: key, value: savedService);
      debugPrint('[ChurchPower] terminal to $peerId done, sent=$sent');
    }
  }
}

// ---------- Live power badge on the peer cards ----------
// Listens to the Worker's live line (/api/pcs/live, a websocket, fork key or device token): the
// Worker sends every church PC's state and plug reading the moment a plug reports, a PC checks in
// or a PC's line drops. Only while at least one card with a plug is on screen. If the line is down,
// it asks /api/pcs every 5 s instead and tries the line again every 15 s. The Worker decides which PC has a plug, so a PC whose plug was moved (the NUC,
// 12/05/2026) shows nothing.
//
// Filip, 12/18/2026: off = an unlit bolt and nothing else; on = a lit bolt, "On" and the watts;
// plug not answering = a different icon. The watts alone can lie: that night Projection was
// RUNNING while its plug's meter sat frozen at "2.1 W" and he read the card as off. So "on" comes
// from the Worker's state (a PC that checks in is running), and a number is shown only while the
// meter is live (its energy total moved in the last 5 minutes and the Worker does not call it
// stuck). A running PC with a frozen meter says "On · no reading".

enum ChurchPowerState { on, off, noConnection, unknown }

class ChurchReading {
  final ChurchPowerState state;
  final double? watts; // null = no live number
  final String worker; // the Worker's own state word, for the tooltip
  const ChurchReading(this.state, this.watts, this.worker);
}

class ChurchWatts {
  static const _every = Duration(seconds: 5);
  static const _meterFresh = Duration(minutes: 5);
  static final readings = ValueNotifier<Map<String, ChurchReading>>({});
  static Timer? _timer;
  static int _users = 0;
  static bool _busy = false;
  static int _fails = 0;
  static WebSocket? _ws;
  static bool _dialing = false;
  static DateTime _nextDial = DateTime(0);
  static List _rows = const [];

  static void attach() {
    _users++;
    if (_timer != null) return;
    _tick();
    _timer = Timer.periodic(_every, (_) => _tick());
  }

  static void detach() {
    _users--;
    if (_users > 0) return;
    _users = 0;
    _timer?.cancel();
    _timer = null;
    _ws?.close();
    _ws = null;
  }

  // Every 5 s: line up = only re-read the last rows (a meter can go stale with no new message);
  // line down = ask /api/pcs, and redial the line every 15 s.
  static void _tick() {
    if (_ws != null) {
      _apply(_rows);
      return;
    }
    _poll();
    if (!_dialing && DateTime.now().isAfter(_nextDial)) _dial();
  }

  static Future<void> _dial() async {
    final c = ChurchPower._load();
    if (c == null) return;
    _dialing = true;
    _nextDial = DateTime.now().add(const Duration(seconds: 15));
    try {
      final ws = await WebSocket.connect(
              '${c.url.replaceFirst(RegExp('^http'), 'ws')}/api/pcs/live',
              headers: c.headers)
          .timeout(const Duration(seconds: 10));
      ws.pingInterval = const Duration(seconds: 20);
      if (_timer == null) {
        ws.close();
        return;
      }
      _ws = ws;
      ws.listen((m) {
        try {
          final j = jsonDecode(m is String ? m : utf8.decode(m as List<int>));
          if (j is Map && j['pcs'] is List) {
            _fails = 0;
            _apply(j['pcs'] as List);
          }
        } catch (_) {}
      }, onDone: _lineDown, onError: (_) => _lineDown(), cancelOnError: true);
    } catch (_) {
    } finally {
      _dialing = false;
    }
  }

  static void _lineDown() {
    _ws = null;
    if (_timer != null) _poll(); // straight away: the Worker may be gone
  }

  static void _apply(List rows) {
    _rows = rows;
    final out = <String, ChurchReading>{};
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final pc in rows) {
      if (pc is! Map || pc['power'] != true) continue;
      out[ChurchPower._clean(pc['id'].toString())] = read(pc, now);
    }
    if (!_same(out, readings.value)) readings.value = out;
  }

  static bool _same(Map<String, ChurchReading> a, Map<String, ChurchReading> b) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      final x = a[k], y = b[k];
      if (y == null || x!.state != y.state || x.watts != y.watts || x.worker != y.worker) return false;
    }
    return true;
  }

  static ChurchReading read(Map pc, int now) {
    final st = pc['state']?.toString() ?? '';
    final w = pc['watts'];
    final at = pc['meterAt'];
    final plugUp = pc['plugOnline'] == true;
    final live = plugUp &&
        pc['stuck'] != true &&
        w is num &&
        at is num &&
        now - at.toInt() < _meterFresh.inMilliseconds;
    final watts = live ? w.toDouble() : null;
    // running = it checked in (or draws power); starting / frozen still have the power on.
    if (st == 'running' || st == 'starting' || st == 'frozen') {
      return ChurchReading(ChurchPowerState.on, watts, st);
    }
    if (st == 'unreachable' || !plugUp) {
      return ChurchReading(ChurchPowerState.noConnection, null, st);
    }
    if (st == 'off') return ChurchReading(ChurchPowerState.off, watts, st);
    return ChurchReading(ChurchPowerState.unknown, null, st); // stuck: can't tell
  }

  static Future<void> _poll() async {
    if (_busy) return;
    final c = ChurchPower._load();
    if (c == null) return;
    _busy = true;
    try {
      final r = await http
          .get(Uri.parse('${c.url}/api/pcs'), headers: c.headers)
          .timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) throw Exception('http ${r.statusCode}');
      final j = jsonDecode(r.body);
      _fails = 0;
      _apply((j is Map ? j['pcs'] as List? : null) ?? const []);
    } catch (_) {
      // Worker not answering: keep the last badges for a few tries, then say "no connection".
      if (++_fails >= 3 && readings.value.isNotEmpty) {
        readings.value = {
          for (final k in readings.value.keys)
            k: const ChurchReading(ChurchPowerState.noConnection, null, 'unreachable')
        };
      }
    } finally {
      _busy = false;
    }
  }

  /// What the card shows for a reading. Kept apart from the widget so it can be tested.
  static ChurchBadge badge(ChurchReading r) {
    final w = r.watts;
    switch (r.state) {
      case ChurchPowerState.on:
        if (r.worker == 'frozen') {
          return ChurchBadge(Icons.bolt, ChurchTone.warn,
              'On${w == null ? '' : ' · ${format(w)}'}',
              'Power is on but the PC stopped checking in');
        }
        return ChurchBadge(
            Icons.bolt,
            ChurchTone.lit,
            'On · ${w == null ? 'no reading' : format(w)}',
            w == null
                ? 'On. Its plug meter is not updating, so there is no power reading'
                : 'On. Power use right now, from its Shelly plug');
      case ChurchPowerState.off:
        return ChurchBadge(Icons.bolt, ChurchTone.dim, null,
            w == null ? 'Off' : 'Off (${format(w)}, standby)');
      case ChurchPowerState.noConnection:
        return const ChurchBadge(Icons.power_off, ChurchTone.dim, null,
            'No connection to its power plug');
      case ChurchPowerState.unknown:
        return const ChurchBadge(Icons.bolt, ChurchTone.dim, '?',
            "Its plug meter is stuck, so it can't tell if the PC is on");
    }
  }

  static String format(double w) =>
      w >= 10 ? '${w.round()} W' : '${w.toStringAsFixed(1)} W';
}

enum ChurchTone { lit, warn, dim }

class ChurchBadge {
  final IconData icon;
  final ChurchTone tone;
  final String? text; // null = icon only
  final String tip;
  const ChurchBadge(this.icon, this.tone, this.text, this.tip);
}

/// After a card's name: lit bolt "On · 112 W" (running), unlit bolt (off), a crossed-out plug
/// (plug or power website not answering). Empty for a PC with no plug.
class ChurchWattsLabel extends StatefulWidget {
  final String peerId;
  const ChurchWattsLabel(this.peerId, {Key? key}) : super(key: key);

  @override
  State<ChurchWattsLabel> createState() => _ChurchWattsLabelState();
}

class _ChurchWattsLabelState extends State<ChurchWattsLabel> {
  late final bool _hasPlug;

  @override
  void initState() {
    super.initState();
    _hasPlug = !widget.peerId.startsWith('android-') &&
        ChurchPower.seatFor(widget.peerId) == null &&
        ChurchPower.plugFor(widget.peerId) != null;
    if (_hasPlug) ChurchWatts.attach();
  }

  @override
  void dispose() {
    if (_hasPlug) ChurchWatts.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasPlug) return const SizedBox.shrink();
    return ValueListenableBuilder<Map<String, ChurchReading>>(
      valueListenable: ChurchWatts.readings,
      builder: (context, map, _) {
        final r = map[ChurchPower._clean(widget.peerId)];
        if (r == null) return const SizedBox.shrink();
        final dim = Theme.of(context).textTheme.titleLarge?.color?.withOpacity(0.35);
        final textColor = Theme.of(context).textTheme.titleLarge?.color?.withOpacity(0.6);
        final b = ChurchWatts.badge(r);
        final icon = b.icon;
        final iconColor = b.tone == ChurchTone.lit
            ? Colors.amber.shade600
            : b.tone == ChurchTone.warn
                ? Colors.orange.shade400
                : dim;
        final text = b.text;
        final tip = b.tip;
        return Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: tip,
            waitDuration: const Duration(milliseconds: 600),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 13, color: iconColor),
              if (text != null) ...[
                const SizedBox(width: 1),
                Text(text, style: TextStyle(fontSize: 11, color: textColor)),
              ],
            ]),
          ),
        );
      },
    );
  }
}
