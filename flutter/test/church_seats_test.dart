import 'dart:async';

import 'package:flutter_hbb/common/church_power.dart';
import 'package:flutter_hbb/desktop/pages/seat_rdp_tab.dart';
import 'package:flutter_test/flutter_test.dart';

const casier = ChurchSeat('nuc-casier', '190681964', 'Casier', r'PC\Casier');
const secretar =
    ChurchSeat('nuc-secretar', '190681964', 'Secretar', r'PC\Secretar');

/// The settings of every card, and a tunnel that reads the NUC's a moment
/// after it was started, like the real one.
class Rig {
  final store = <String, String>{
    'nuc-casier/rdp_password': 'c-pass',
    'nuc-secretar/rdp_password': 's-pass',
  };
  final signedIn = <String>[];
  late final logins = SeatLogins((id, key) async => store['$id/$key'] ?? '',
      (id, key, value) async => store['$id/$key'] = value);

  String nuc(String key) => store['190681964/$key'] ?? '';

  Future<void> open(ChurchSeat s, String ctl) => logins.open(s, ctl, () async {
        Timer(const Duration(milliseconds: 40), () {
          signedIn.add('${s.name}: ${nuc('rdp_username')} '
              '${nuc('rdp_password')} tab ${nuc('rdp_view_ctl')}');
          logins.started(s.id);
        });
      });
}

void main() {
  test('two seats opened at once each sign in as themselves', () async {
    final rig = Rig();
    await Future.wait([rig.open(casier, '1001'), rig.open(secretar, '1002')]);
    expect(rig.signedIn, [
      r'Casier: PC\Casier c-pass tab 1001',
      r'Secretar: PC\Secretar s-pass tab 1002',
    ]);
  });

  test('the NUC card gets its own login back', () async {
    final rig = Rig();
    rig.store['190681964/rdp_username'] = 'admin';
    rig.store['190681964/rdp_password'] = 'own';
    await rig.open(casier, '1001');
    expect([rig.nuc('rdp_username'), rig.nuc('rdp_password')], ['admin', 'own']);
  });

  test('a seat login left on the NUC card is not taken for its own', () async {
    final rig = Rig();
    rig.store['190681964/rdp_username'] = ChurchPower.seats[1].user;
    rig.store['190681964/rdp_password'] = 'left';
    await rig.open(casier, '1001');
    expect([rig.nuc('rdp_username'), rig.nuc('rdp_password')], ['', '']);
  });

  test('a seat that cannot open does not block the next one', () async {
    final rig = Rig();
    final broken = rig.logins.open(casier, '1001', () => throw 'no window');
    await expectLater(broken, throwsA('no window'));
    expect(rig.nuc('rdp_view_ctl'), ''); // the port that nobody read is gone
    await rig.open(secretar, '1002');
    expect(rig.signedIn, hasLength(1));
  });

  test('a tab closed while it waited for its turn opens nothing', () async {
    final rig = Rig();
    final first = rig.open(casier, '1001'), second = rig.open(secretar, '1002');
    rig.logins.started(secretar.id);
    await Future.wait([first, second]);
    expect(rig.signedIn, hasLength(1));
    await rig.open(secretar, '1003');
    expect(rig.signedIn, hasLength(2));
  });

  group('a connected seat ends', () {
    String? text(String line) => SeatRdpSession.endedText(line, 'Casier');

    test('signed out or closed on the PC: the tab closes', () {
      for (final n in [1, 2, 11, 12]) {
        expect(text('state disconnected reason=$n'), isNull);
      }
    });

    test('the line dropped: the tab says so', () {
      expect(text('state disconnected reason=0'), contains('was lost'));
      expect(text('state disconnected reason=2308'), contains('was lost'));
      expect(text('state disconnected'), contains('was lost'));
      expect(text(''), contains('was lost'));
    });

    test('someone opened it elsewhere', () {
      expect(text('state disconnected reason=5'), contains('somewhere else'));
    });
  });

  group('double-click on a card with a plug', () {
    bool asks(ChurchReading? r, {bool online = false, bool booting = false}) =>
        ChurchPower.asksPowerOn(
            online: online, booting: booting, hasPlug: true, reading: r);

    test('the plug says it runs: connects, even when the dot says offline', () {
      expect(asks(const ChurchReading(ChurchPowerState.on, 112, 'running')),
          isFalse);
    });

    test('off, starting, not answering or not known: asks', () {
      expect(asks(const ChurchReading(ChurchPowerState.off, 2, 'off')), isTrue);
      expect(asks(const ChurchReading(ChurchPowerState.on, 40, 'starting')),
          isTrue);
      expect(
          asks(const ChurchReading(ChurchPowerState.on, 40, 'frozen')), isTrue);
      expect(
          asks(const ChurchReading(
              ChurchPowerState.noConnection, null, 'unreachable')),
          isTrue);
      expect(asks(null), isTrue);
    });

    test('online, or just powered on: connects', () {
      expect(asks(null, online: true), isFalse);
      expect(asks(null, booting: true), isFalse);
    });
  });

  test('power on names the PC, never a plug id', () {
    expect(ChurchPower.onBody('123 456 789'), {'peer': '123456789', 'on': true});
    expect(ChurchPower.onBody('nuc-casier'), {'peer': '190681964', 'on': true});
  });
}
