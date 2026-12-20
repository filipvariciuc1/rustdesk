// Android devices (phones, tablets) as cards and tabs (fork-only, Windows).
//
// Config: %APPDATA%\RustDesk\config\church-android.json, read again when the
// file changes:
//   { "devices": [ {
//       "id": "android-oneplus-15",      (must start with "android-")
//       "name": "OnePlus 15",            (card and tab label)
//       "command": ["bash.exe", "droid-open.sh", "<finder.sh>", "<title>"],
//       "title": "RD OnePlus 15",        (the scrcpy window title to look for)
//       "serials": ["<adb serial>"],     (for the online dot)
//       "timeout": 60,                   (seconds to wait for the window)
//       "pinVault": "<vault name>" } ] } (optional: lock PIN in Filip's DPAPI
//                                         vault; the tab types it by itself)
//
// The command must end up showing a window with exactly that title (scrcpy
// --window-title). desktop/pages/android_tab.dart places it inside a tab.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../consts.dart';
import '../desktop/pages/computers_tab.dart';
import '../models/peer_model.dart';
import '../models/platform_model.dart';
import '../utils/multi_window_manager.dart';
import 'church_sync.dart';

const kAndroidIdPrefix = 'android-';

class AndroidDevice {
  final String id, name, title;
  final List<String> command, serials;
  final int timeout;
  // Phone app: "host:port" the phone opens it at (null = work it out on the
  // PC, empty = PC only), and whether opening it wakes the screen.
  final String? addr;
  final bool? power;
  // Name of the lock PIN in the vault (`vault pipe <name>`). The PIN itself
  // never sits in this file, the config or a log.
  final String? pinVault;

  AndroidDevice(this.id, this.name, this.title, this.command, this.serials,
      this.timeout,
      [this.addr, this.power, this.pinVault]);

  static AndroidDevice? fromJson(dynamic j) {
    if (j is! Map) return null;
    final id = j['id'], name = j['name'], title = j['title'];
    final command = j['command'];
    if (id is! String || !id.startsWith(kAndroidIdPrefix)) return null;
    if (name is! String || title is! String || command is! List) return null;
    if (command.isEmpty) return null;
    final serials = j['serials'];
    final timeout = j['timeout'];
    final addr = j['addr'], power = j['power'], pinVault = j['pinVault'];
    return AndroidDevice(
        id,
        name,
        title,
        command.map((e) => '$e').toList(growable: false),
        serials is List
            ? serials.map((e) => '$e').toList(growable: false)
            : const [],
        timeout is int && timeout > 0 ? timeout : 60,
        addr is String ? addr : null,
        power is bool ? power : null,
        pinVault is String && pinVault.isNotEmpty ? pinVault : null);
  }
}

class ChurchAndroid {
  static List<AndroidDevice> _devices = const [];
  static DateTime? _stamp;
  static DateTime _checked = DateTime.fromMillisecondsSinceEpoch(0);

  static File? _file() {
    if (!Platform.isWindows) return null;
    final appData = Platform.environment['APPDATA'];
    if (appData == null) return null;
    return File('$appData\\RustDesk\\config\\church-android.json');
  }

  static List<dynamic>? _phoneSrc;

  /// The devices in the config file. Looks at the file at most every 2 s.
  /// Phone app: the list the PC sent over the sync.
  static List<AndroidDevice> get devices {
    if (!Platform.isWindows) {
      final src = ChurchSync.phoneDevices;
      if (!identical(src, _phoneSrc)) {
        _phoneSrc = src;
        _devices = src
            .map(AndroidDevice.fromJson)
            .whereType<AndroidDevice>()
            .toList(growable: false);
      }
      return _devices;
    }
    final now = DateTime.now();
    if (now.difference(_checked).inSeconds < 2) return _devices;
    _checked = now;
    final f = _file();
    if (f == null) return _devices;
    try {
      if (!f.existsSync()) {
        _stamp = null;
        return _devices = const [];
      }
      final m = f.lastModifiedSync();
      if (m == _stamp) return _devices;
      final j = jsonDecode(f.readAsStringSync());
      final list = j is Map ? j['devices'] : null;
      _devices = list is List
          ? list
              .map(AndroidDevice.fromJson)
              .whereType<AndroidDevice>()
              .toList(growable: false)
          : const [];
      _stamp = m;
    } catch (e) {
      debugPrint('[android] bad church-android.json: $e');
    }
    return _devices;
  }

  /// Runs on every connect: the prefix test keeps it free for real peers.
  static AndroidDevice? deviceFor(String? id) {
    if (id == null || !id.startsWith(kAndroidIdPrefix)) return null;
    for (final d in devices) {
      if (d.id == id) return d;
    }
    return null;
  }

  static List<Peer> peers() => devices
      .map((d) => Peer.fromJson(
          {'id': d.id, 'alias': d.name, 'platform': kPeerPlatformAndroid}))
      .toList();

  static Peers? _model;
  static String _sig = '';
  static String _sigOf(List<Peer> l) =>
      l.map((p) => '${p.id}|${p.alias}').join(',');

  /// The list behind the Android peer tab. Rust never sends it: the view
  /// calls refreshPeers() when it builds.
  static Peers get peersModel => _model ??= Peers(
      name: 'android peer',
      loadEvent: 'load_android_peers',
      getInitPeers: () {
        final l = peers();
        _sig = _sigOf(l);
        return l.obs;
      });

  static void refreshPeers() {
    final m = peersModel;
    final l = peers();
    final sig = _sigOf(l);
    if (sig == _sig) return;
    _sig = sig;
    Future.microtask(() {
      m.peers = l;
      m.event = UpdateEvent.load;
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      m.notifyListeners();
    });
  }

  /// Phone app: the PC sent a new device list.
  static void onDevicesChanged() {
    refreshPeers();
    gFFI.peerTabModel.refreshAndroidTab();
  }

  /// Phone app: opens the device's screen full screen (own scrcpy client).
  static Future<void> openOnPhone(AndroidDevice d) async {
    final addr = d.addr ?? '';
    if (addr.isEmpty) {
      showToast('${d.name} opens from the PC only.');
      return;
    }
    final host = addr.split(':').first;
    try {
      for (final i in await NetworkInterface.list()) {
        if (i.addresses.any((a) => a.address == host)) {
          showToast('This is this phone.');
          return;
        }
      }
    } catch (_) {}
    try {
      await platformFFI.invokeMethod('open_device_screen',
          {'name': d.name, 'addr': addr, 'power': d.power ?? true});
    } catch (e) {
      showToast('Could not open ${d.name}.');
    }
  }

  /// Opens the device's screen as a tab in the remote window (main window
  /// only; other windows forward a connect to the main one).
  static Future<bool> openTab(AndroidDevice d) async {
    final args = jsonEncode({'id': d.id});
    var r = await rustDeskWinManager.call(
        WindowType.RemoteDesktop, kWindowOpenAndroidTab, args);
    if (r.windowId == kInvalidWindowId) {
      await rustDeskWinManager.newRemoteDesktop(kComputersTabKey);
      for (var i = 0; i < 17; i++) {
        await Future.delayed(const Duration(milliseconds: 300));
        try {
          r = await rustDeskWinManager.call(
              WindowType.RemoteDesktop, kWindowOpenAndroidTab, args);
        } catch (_) {
          continue;
        }
        if (r.result == 'ok') break;
      }
    }
    return r.result == 'ok';
  }
}
