// PC <-> phone card sync (fork-only). Keeps the cards the same on the PC app
// and the phone app: recent (and its order), favorites, names, tab order and
// shown tabs, sorting, and the Android devices list (PC to phone only).
//
// The PC (Windows, main window) keeps the shared doc in
//   %APPDATA%\RustDesk\config\church-sync.json   {key, doc, last}
// and answers POST /sync on port 21190 (LAN and Tailscale) with header
// X-Church-Sync: <key>. The phone keeps its own copy in its app documents
// folder (church-sync.json) and reads where to find the PC from
// church-sync-peer.json: {"urls": ["http://<pc>:21190", ...], "key": "..."}.
//
// Both apps also sync through an always-on hub (Cloudflare Worker, source in
// church-sync-hub/ at the repo root, same key, same merge). So a change made
// while the other app is closed, the PC is off, or the phone is away from
// home waits in the hub and lands the next time that app syncs. The hub is
// tried first; the LAN path above is the fallback when the internet is down.
//
// Every few seconds each side compares what it shows now with what it showed
// after the last round ("last"). Anything different is a change made here and
// gets the time now ("t"). The two docs merge item by item, newest t wins,
// and the result is written back into the app. Peers removed on one side
// become a tombstone ("x": 1) and are removed on the other side too.
//
// Never synced: saved passwords ("hash"), rdp_* / os-* options, tokens.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../common.dart';
import '../consts.dart';
import '../desktop/pages/computers_tab.dart' show forwardSyncReload;
import '../models/model.dart';
import '../models/platform_model.dart';
import 'church_android.dart';
import 'church_power.dart';
import 'widgets/peers_view.dart' show peerSort;

const kChurchSyncPort = 21190;
const kChurchSyncHub = 'https://church-sync.hz-relay-mi5cp4r0.workers.dev';
const _kGroups = ['recent', 'fav', 'tabs', 'sort', 'devices', 'info'];

class ChurchSync {
  static bool _started = false;
  static Future<void> _chain = Future.value();
  static HttpServer? _server;
  static String _dir = '';
  static Map<String, dynamic> _state = {};
  static Map<String, dynamic>? _peerCfg;
  static List<dynamic> _phoneDevices = const [];
  static Map<String, dynamic> _info = const {};

  static bool get _isPc => isWindows;

  /// The Android device entries the PC sent (phone only).
  static List<dynamic> get phoneDevices => _phoneDevices;

  /// The "user@computer" line under a card. Each app only learns these when
  /// it connects, so a field this app does not know comes from the other app.
  static String cardLine(
      String id, String username, String hostname, bool hideUsername) {
    final i = _info[id.replaceAll(' ', '')];
    if (i is Map) {
      if (username.isEmpty) username = '${i['u'] ?? ''}';
      if (hostname.isEmpty) hostname = '${i['h'] ?? ''}';
    }
    if (hideUsername) return hostname;
    final at = username.isNotEmpty && hostname.isNotEmpty ? '@' : '';
    return '$username$at$hostname';
  }

  static File get _stateFile => File(_isPc
      ? '$_dir\\church-sync.json'
      : '$_dir/church-sync.json');

  /// Starts the sync once per app: Windows main window, or Android.
  static Future<void> start() async {
    if (_started) return;
    if (isWindows) {
      if (desktopType != DesktopType.main) return;
    } else if (!isAndroid) {
      return;
    }
    _started = true;
    try {
      if (_isPc) {
        final appData = Platform.environment['APPDATA'];
        if (appData == null) return;
        _dir = '$appData\\RustDesk\\config';
      } else {
        _dir = (await getApplicationDocumentsDirectory()).path;
        _loadPeerCfg();
      }
      _loadState();
      _setPhoneDevices();
      if (_isPc) await _serve();
      if (!_isPc) WidgetsBinding.instance.addObserver(_Resume());
      await _queueRound();
      Timer.periodic(Duration(seconds: _isPc ? 5 : 8), (_) => _queueRound());
    } catch (e) {
      debugPrint('[sync] start failed: $e');
    }
  }

  /// Phone: sync now (app opened, card changed).
  static void kick() {
    if (_started) _queueRound();
  }

  // ---------- files ----------

  static void _loadState() {
    try {
      final f = _stateFile;
      if (f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is Map<String, dynamic>) _state = j;
      }
    } catch (e) {
      debugPrint('[sync] bad state file: $e');
    }
    if (_isPc && (_state['key'] ?? '').toString().length < 16) {
      final r = Random.secure();
      _state['key'] =
          List.generate(24, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'))
              .join();
      _saveState();
    }
  }

  static void _saveState() {
    try {
      final f = _stateFile;
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(_state), flush: true);
      tmp.renameSync(f.path);
    } catch (e) {
      debugPrint('[sync] save failed: $e');
    }
  }

  static void _loadPeerCfg() {
    try {
      final f = File('$_dir/church-sync-peer.json');
      if (!f.existsSync()) return;
      final j = jsonDecode(f.readAsStringSync());
      if (j is Map<String, dynamic>) _peerCfg = j;
    } catch (e) {
      debugPrint('[sync] bad peer file: $e');
    }
  }

  static void _setPhoneDevices() {
    final inf = (_state['doc'] as Map?)?['info'];
    final iv = inf is Map ? inf['v'] : null;
    final info = iv is Map ? Map<String, dynamic>.from(iv) : <String, dynamic>{};
    if (jsonEncode(info) != jsonEncode(_info)) {
      final first = _info.isEmpty;
      _info = info;
      if (!first) bind.mainLoadRecentPeers();
    }
    if (_isPc) return;
    final d = (_state['doc'] as Map?)?['devices'];
    final v = d is Map ? d['v'] : null;
    final list = v is List ? v : const [];
    final changed = jsonEncode(list) != jsonEncode(_phoneDevices);
    _phoneDevices = list;
    if (changed) ChurchAndroid.onDevicesChanged();
  }

  // ---------- one round ----------

  static Future<Map<String, dynamic>?> _queueRound(
      [Map<String, dynamic>? incoming]) {
    final c = Completer<Map<String, dynamic>?>();
    _chain = _chain.then((_) async {
      try {
        c.complete(await _round(incoming));
      } catch (e) {
        debugPrint('[sync] round failed: $e');
        c.complete(null);
      }
    });
    return c.future;
  }

  static Future<Map<String, dynamic>?> _round(
      Map<String, dynamic>? incoming) async {
    final s = await _snapshot();
    if (s == null) return null;
    final last = _state['last'] as Map<String, dynamic>?;
    // An empty list where there were cards means "not loaded yet", never
    // "remove them all".
    final lastPeers = (last?['peers'] as Map?)?.length ?? 0;
    if ((s['peers'] as Map).isEmpty && lastPeers > 0) return null;

    final now = DateTime.now().millisecondsSinceEpoch;
    var doc = _merge(_asMap(_state['doc']), _changes(s, last, now));
    if (incoming != null) doc = _merge(doc, incoming);
    // The PC answers the phone's LAN call fast and talks to the hub on its
    // own timer rounds only.
    if (incoming == null) {
      final r = await _post(doc);
      if (r != null) doc = _merge(r, doc);
    }
    final wrote = await _apply(doc, s);
    _state['doc'] = doc;
    _state['last'] = wrote ? syncedState(await _snapshot() ?? s, s, doc) : s;
    _saveState();
    _setPhoneDevices();
    return doc;
  }

  /// What both sides know after a round that wrote something: [shown] now,
  /// without what a person changed here since the round began ([before]).
  /// That change is not in [doc], so it must still count as new next round:
  /// saved as already known, the old value would be put back over it.
  static Map<String, dynamic> syncedState(Map<String, dynamic> shown,
      Map<String, dynamic> before, Map<String, dynamic> doc) {
    final r = Map<String, dynamic>.from(shown);
    final now = shown['peers'] as Map, was = before['peers'] as Map;
    final written = (doc['peers'] as Map?) ?? const {};
    final peers = <String, dynamic>{};
    for (final id in {...was.keys, ...now.keys}) {
      final w = written[id];
      final gone = w is Map && w['x'] == 1;
      final asWritten = now[id] == null
          ? gone
          : w is Map && !gone && '${w['a'] ?? ''}' == '${now[id]['a']}';
      final v = asWritten ? now[id] : was[id];
      if (v != null) peers['$id'] = v;
    }
    r['peers'] = peers;
    // The recent order moves with every write, and the rest is not set by hand.
    for (final g in const ['fav', 'tabs', 'sort']) {
      final w = doc[g];
      if (jsonEncode(shown[g]) == jsonEncode(before[g])) continue;
      if (w is Map && jsonEncode(w['v']) == jsonEncode(shown[g])) continue;
      r[g] = before[g];
    }
    return r;
  }

  static Map<String, dynamic> _asMap(dynamic m) =>
      m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};

  /// What this app shows now. Null when the peer list cannot be read yet.
  static Future<Map<String, dynamic>?> _snapshot() async {
    final raw = await bind.mainLoadRecentPeersForAb(filter: '');
    if (raw.isEmpty) return null;
    final list = jsonDecode(raw);
    if (list is! List) return null;
    final peers = <String, dynamic>{};
    final recent = <String>[];
    final info = <String, dynamic>{};
    for (final p in list) {
      if (p is! Map) continue;
      final id = '${p['id'] ?? ''}';
      // What this app learned on connect: the card line under the name.
      final u = '${p['username'] ?? ''}', h = '${p['hostname'] ?? ''}';
      if (id.isNotEmpty && (u.isNotEmpty || h.isNotEmpty)) {
        info[id] = {if (u.isNotEmpty) 'u': u, if (h.isNotEmpty) 'h': h};
      }
      if (!_syncable(id)) continue;
      // Only these fields: never 'hash' (the saved password).
      peers[id] = {'a': '${p['alias'] ?? ''}', 'p': '${p['platform'] ?? ''}'};
      recent.add(id);
    }
    final s = <String, dynamic>{
      'peers': peers,
      'recent': recent,
      'info': info,
      'fav': (await bind.mainGetFav()).toList(),
      'tabs': {
        'order': bind.getLocalFlutterOption(k: kOptionPeerTabOrder),
        'visible': bind.getLocalFlutterOption(k: kOptionPeerTabVisible),
      },
      'sort': bind.getLocalFlutterOption(k: kOptionPeerSorting),
    };
    if (_isPc) s['devices'] = _pcDevices();
    return s;
  }

  /// Seat cards need Windows RDP and Android device cards are not peers.
  static bool _syncable(String id) =>
      id.isNotEmpty &&
      !id.startsWith(kAndroidIdPrefix) &&
      ChurchPower.seatFor(id) == null;

  /// The PC's Android devices for the phone, with where the phone can reach
  /// each one ("addr", empty = PC only) and whether to wake it ("power").
  static List<dynamic> _pcDevices() {
    final out = <dynamic>[];
    for (final d in ChurchAndroid.devices) {
      final cmd = d.command;
      var addr = d.addr ?? '';
      if (d.addr == null && !cmd.any((c) => c.contains('church-tablet'))) {
        final cands = [
          ...cmd.where((c) => c.startsWith('tcp:')).map((c) => c.substring(4)),
          ...d.serials,
        ];
        final re = RegExp(r'^(\d+\.\d+\.\d+\.\d+):(\d+)$');
        for (final c in cands) {
          final m = re.firstMatch(c);
          if (m != null && !m.group(1)!.startsWith('127.')) {
            addr = c;
            break;
          }
        }
      }
      out.add({
        'id': d.id,
        'name': d.name,
        'title': d.title,
        'command': ['phone'],
        'addr': addr,
        'power': d.power ?? !cmd.contains('--no-power-on'),
      });
    }
    return out;
  }

  /// Items that changed here since the last round, stamped [now]. With no
  /// last round yet everything is stamped 0, so the other side wins and
  /// lists are joined, not replaced.
  static Map<String, dynamic> _changes(
      Map<String, dynamic> s, Map<String, dynamic>? last, int now) {
    final first = last == null;
    final c = <String, dynamic>{};
    final lp = (last?['peers'] as Map?) ?? const {};
    final sp = s['peers'] as Map;
    final peers = <String, dynamic>{};
    sp.forEach((id, v) {
      final o = lp[id];
      if (first) {
        peers[id] = {...v, 't': 0};
      } else if (o == null || o['a'] != v['a']) {
        peers[id] = {...v, 't': now};
      }
    });
    if (!first) {
      lp.forEach((id, v) {
        if (!sp.containsKey(id)) peers[id] = {...v, 'x': 1, 't': now};
      });
    }
    c['peers'] = peers;
    for (final g in _kGroups) {
      if (!s.containsKey(g)) continue;
      if (first) {
        c[g] = {'v': s[g], 't': 0};
      } else if (jsonEncode(s[g]) != jsonEncode(last[g])) {
        c[g] = {'v': s[g], 't': now};
      }
    }
    return c;
  }

  static int _t(dynamic m) => m is Map && m['t'] is int ? m['t'] as int : 0;

  /// Newest wins, item by item. On a tie [a] wins.
  static Map<String, dynamic> _merge(
      Map<String, dynamic> a, Map<String, dynamic> b) {
    final r = <String, dynamic>{};
    final peers = <String, dynamic>{...?(a['peers'] as Map?)};
    ((b['peers'] as Map?) ?? const {}).forEach((id, v) {
      final o = peers[id];
      if (o == null || _t(v) > _t(o)) peers[id] = v;
    });
    r['peers'] = peers;
    for (final g in _kGroups) {
      final ga = a[g], gb = b[g];
      if (ga == null || gb == null) {
        if ((ga ?? gb) != null) r[g] = ga ?? gb;
        continue;
      }
      final ta = _t(ga), tb = _t(gb);
      final win = tb > ta ? gb : ga;
      final lose = identical(win, ga) ? gb : ga;
      if ((g == 'recent' || g == 'fav') && (ta == 0 || tb == 0)) {
        // A side that never synced adds its cards, it does not drop others.
        final l = <String>[...(win['v'] as List).map((e) => '$e')];
        for (final e in (lose['v'] as List)) {
          if (!l.contains('$e')) l.add('$e');
        }
        r[g] = {'v': l, 't': max(ta, tb)};
      } else if (g == 'info' && win['v'] is Map && lose['v'] is Map) {
        // Each app knows only the PCs it connected to: keep both, the
        // newer side's value first, field by field.
        final m = <String, dynamic>{};
        for (final src in [lose['v'] as Map, win['v'] as Map]) {
          src.forEach((id, v) {
            if (v is! Map) return;
            final o = Map<String, dynamic>.from((m['$id'] as Map?) ?? {});
            v.forEach((k, x) {
              if ('$x'.isNotEmpty) o['$k'] = '$x';
            });
            m['$id'] = o;
          });
        }
        r[g] = {'v': m, 't': max(ta, tb)};
      } else {
        r[g] = win;
      }
    }
    return r;
  }

  /// Writes [doc] into this app. Returns true if anything was written.
  static Future<bool> _apply(
      Map<String, dynamic> doc, Map<String, dynamic> s) async {
    var wrote = false;
    var uiChanged = false;
    final have = s['peers'] as Map;
    final peers = (doc['peers'] as Map?) ?? const {};
    for (final e in peers.entries) {
      final id = '${e.key}';
      final v = e.value;
      if (v is! Map || !_syncable(id)) continue;
      final h = have[id];
      if (v['x'] == 1) {
        if (h != null) {
          await bind.mainRemovePeer(id: id);
          wrote = true;
        }
        continue;
      }
      final alias = '${v['a'] ?? ''}';
      if (h == null) {
        final p = '${v['p'] ?? ''}';
        await bind.mainSetPeerOption(
            id: id, key: 'church_platform', value: p.isEmpty ? 'Windows' : p);
        wrote = true;
      }
      if ('${h?['a'] ?? ''}' != alias) {
        await bind.mainSetPeerAlias(id: id, alias: alias);
        wrote = true;
      }
    }

    final fav = doc['fav'];
    if (fav is Map && fav['v'] is List) {
      final want = (fav['v'] as List).map((e) => '$e').toList();
      if (jsonEncode(want) != jsonEncode(s['fav'])) {
        await bind.mainStoreFav(favs: want);
        wrote = true;
      }
    }

    final tabs = doc['tabs'];
    if (tabs is Map && tabs['v'] is Map) {
      final v = tabs['v'] as Map;
      final st = s['tabs'] as Map;
      final order = '${v['order'] ?? ''}', vis = '${v['visible'] ?? ''}';
      if (order != st['order'] || vis != st['visible']) {
        if (order.isNotEmpty) {
          await bind.setLocalFlutterOption(k: kOptionPeerTabOrder, v: order);
        }
        if (vis.isNotEmpty) {
          await bind.setLocalFlutterOption(k: kOptionPeerTabVisible, v: vis);
        }
        gFFI.peerTabModel.reloadTabOptions();
        uiChanged = true;
      }
    }

    final sort = doc['sort'];
    if (sort is Map && sort['v'] is String) {
      final v = sort['v'] as String;
      if (v.isNotEmpty && v != s['sort']) {
        await bind.setLocalFlutterOption(k: kOptionPeerSorting, v: v);
        peerSort.value = v;
        uiChanged = true;
      }
    }

    // Recent order last: every write above moves that card to the top.
    final rec = doc['recent'];
    if (rec is Map && rec['v'] is List) {
      final now = wrote ? (await _snapshot() ?? s) : s;
      final live = (now['peers'] as Map).keys.map((e) => '$e').toSet();
      final target = <String>[
        ...(rec['v'] as List).map((e) => '$e').where(live.contains)
      ];
      for (final id in now['recent'] as List) {
        if (!target.contains(id)) target.add('$id');
      }
      final cur = (now['recent'] as List).map((e) => '$e').toList();
      if (jsonEncode(cur) != jsonEncode(target)) {
        // The list is newest file first: touch oldest first.
        for (final id in target.reversed) {
          await bind.mainSetPeerOption(id: id, key: 'church_sync', value: '');
          await Future.delayed(const Duration(milliseconds: 15));
        }
        wrote = true;
      }
    }

    if (_isPc && uiChanged) forwardSyncReload();
    if (wrote) {
      bind.mainLoadRecentPeers();
      bind.mainLoadFavPeers();
    }
    // Tabs or sort written count too, else the next round sees them as a
    // change made here and stamps them again.
    return wrote || uiChanged;
  }

  // ---------- transport ----------

  static Future<void> _serve() async {
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, kChurchSyncPort,
          shared: true);
    } catch (e) {
      debugPrint('[sync] cannot listen on $kChurchSyncPort: $e');
      return;
    }
    _server!.listen((req) async {
      try {
        final key = req.headers.value('x-church-sync') ?? '';
        if (req.method != 'POST' ||
            req.uri.path != '/sync' ||
            key.isEmpty ||
            key != _state['key']) {
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        final body = await utf8.decodeStream(req);
        final j = jsonDecode(body);
        final out = await _queueRound(j is Map<String, dynamic> ? j : null);
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(out ?? _state['doc'] ?? {}));
        await req.response.close();
      } catch (e) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
  }

  /// Hub first, then (phone) the PC on the LAN. Returns the merged doc.
  static Future<Map<String, dynamic>?> _post(Map<String, dynamic> doc) async {
    final cfg = _peerCfg;
    final key = '${_isPc ? _state['key'] ?? '' : cfg?['key'] ?? ''}';
    if (key.isEmpty) return null;
    final urls = <String>[
      kChurchSyncHub,
      if (!_isPc)
        ...(cfg?['urls'] as List? ?? const []).map((e) => '$e'),
    ];
    final body = jsonEncode(doc);
    for (var k = 0; k < urls.length; k++) {
      try {
        final r = await http
            .post(Uri.parse('${urls[k]}/sync'),
                headers: {
                  'X-Church-Sync': key,
                  'Content-Type': 'application/json'
                },
                body: body)
            .timeout(Duration(seconds: k == 0 ? 6 : 4));
        if (r.statusCode != 200) continue;
        final j = jsonDecode(r.body);
        if (j is! Map<String, dynamic>) continue;
        return j;
      } catch (_) {}
    }
    return null;
  }
}

/// Phone: sync as soon as the app comes back to the front.
class _Resume extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ChurchSync.kick();
  }
}
