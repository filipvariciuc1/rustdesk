import 'package:flutter_hbb/common/church_sync.dart';
import 'package:flutter_test/flutter_test.dart';

// What counts as "already known" after a sync round that wrote something. A card
// that was changed here while the round ran must still count as changed.
void main() {
  Map<String, dynamic> state(Map<String, String> names,
          {List<String> fav = const ['1'], String sort = 'name'}) =>
      {
        'peers': {
          for (final e in names.entries) e.key: {'a': e.value, 'p': 'Windows'}
        },
        'recent': names.keys.toList(),
        'fav': fav,
        'tabs': {'order': '', 'visible': ''},
        'sort': sort,
      };
  Map<String, dynamic> doc(Map<String, String?> names,
          {List<String> fav = const ['1'], String sort = 'name'}) =>
      {
        'peers': {
          for (final e in names.entries)
            e.key: e.value == null ? {'x': 1, 't': 5} : {'a': e.value, 't': 5}
        },
        'fav': {'v': fav, 't': 5},
        'sort': {'v': sort, 't': 5},
      };
  String? name(Map<String, dynamic> s, String id) =>
      (s['peers'] as Map)[id]?['a'];

  test('the other device renamed 1: known', () {
    final r = ChurchSync.syncedState(state({'1': 'new', '2': 'b'}),
        state({'1': 'old', '2': 'b'}), doc({'1': 'new', '2': 'b'}));
    expect([name(r, '1'), name(r, '2')], ['new', 'b']);
  });

  test('2 was renamed here meanwhile: still counts as changed', () {
    final r = ChurchSync.syncedState(state({'1': 'new', '2': 'mine'}),
        state({'1': 'old', '2': 'b'}), doc({'1': 'new', '2': 'b'}));
    expect([name(r, '1'), name(r, '2')], ['new', 'b']);
  });

  test('cards added and removed by the other device: known', () {
    final r = ChurchSync.syncedState(state({'1': 'a', '3': 'c'}),
        state({'1': 'a', '2': 'b'}), doc({'1': 'a', '2': null, '3': 'c'}));
    expect((r['peers'] as Map).keys, unorderedEquals(['1', '3']));
  });

  test('cards added and removed here meanwhile: still count as changed', () {
    final r = ChurchSync.syncedState(state({'1': 'new', '3': 'mine'}),
        state({'1': 'old', '2': 'b'}), doc({'1': 'new', '2': 'b'}));
    expect((r['peers'] as Map).keys, unorderedEquals(['1', '2']));
  });

  test('a favorite set here meanwhile: still counts as changed', () {
    final r = ChurchSync.syncedState(
        state({'1': 'new'}, fav: ['1', '9'], sort: 'id'),
        state({'1': 'old'}, sort: 'name'),
        doc({'1': 'new'}, sort: 'id'));
    expect(r['fav'], ['1']);
    expect(r['sort'], 'id');
  });
}
