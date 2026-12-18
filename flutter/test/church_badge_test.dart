import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/church_power.dart';
import 'package:flutter_test/flutter_test.dart';

// Every badge a church PC card can show, from the Worker's /api/pcs row to icon + text.
void main() {
  const now = 1800000000000;
  Map pc(String state,
          {num? watts = 2.5,
          num? meterAgo = 10000,
          bool plug = true,
          bool stuck = false}) =>
      {
        'state': state,
        'watts': watts,
        'meterAt': meterAgo == null ? null : now - meterAgo,
        'plugOnline': plug,
        'stuck': stuck,
      };
  ChurchBadge b(Map p) => ChurchWatts.badge(ChurchWatts.read(p, now));

  test('running, live meter: lit bolt, On and the watts', () {
    final x = b(pc('running', watts: 136.4));
    expect(x.icon, Icons.bolt);
    expect(x.tone, ChurchTone.lit);
    expect(x.text, 'On · 136 W');
  });

  test('running, meter older than 5 min: On · no reading, never old watts', () {
    final x = b(pc('running', watts: 2.1, meterAgo: 6 * 60000));
    expect(x.tone, ChurchTone.lit);
    expect(x.text, 'On · no reading');
  });

  test('running but its plug is offline: still On (PC checks in), no watts', () {
    final x = b(pc('running', watts: 120, plug: false));
    expect(x.tone, ChurchTone.lit);
    expect(x.text, 'On · no reading');
  });

  test('running with a stuck meter: On, no watts', () {
    expect(b(pc('running', watts: 80, stuck: true)).text, 'On · no reading');
  });

  test('starting counts as on', () {
    final x = b(pc('starting', watts: 40));
    expect(x.tone, ChurchTone.lit);
    expect(x.text, 'On · 40 W');
  });

  test('frozen: orange bolt, On', () {
    final x = b(pc('frozen', watts: 60));
    expect(x.tone, ChurchTone.warn);
    expect(x.text, 'On · 60 W');
  });

  for (final w in [2.0, 3.0, 4.0]) {
    test('off at $w W standby: unlit bolt, no text', () {
      final x = b(pc('off', watts: w));
      expect(x.icon, Icons.bolt);
      expect(x.tone, ChurchTone.dim);
      expect(x.text, isNull);
    });
  }

  test('off with a flat energy total (meter old): still plain off', () {
    final x = b(pc('off', watts: 2.1, meterAgo: 60 * 60000));
    expect(x.tone, ChurchTone.dim);
    expect(x.text, isNull);
    expect(x.tip, 'Off');
  });

  test('plug unreachable: crossed-out plug icon', () {
    final x = b(pc('unreachable', watts: null, meterAgo: null, plug: false));
    expect(x.icon, Icons.power_off);
    expect(x.text, isNull);
  });

  test('plug offline while Worker says off: no connection', () {
    expect(b(pc('off', plug: false)).icon, Icons.power_off);
  });

  test('Worker says stuck: question mark', () {
    final x = b(pc('stuck', watts: 50, stuck: true));
    expect(x.text, '?');
    expect(x.tone, ChurchTone.dim);
  });

  test('watts format: one decimal under 10 W, whole above', () {
    expect(ChurchWatts.format(2.14), '2.1 W');
    expect(ChurchWatts.format(136.6), '137 W');
  });
}
