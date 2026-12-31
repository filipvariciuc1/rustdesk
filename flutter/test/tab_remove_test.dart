import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_test/flutter_test.dart';

// Which tab is on screen after a tab closes. Closing any other tab must never
// move the person to another PC: keys and clicks would go there.
void main() {
  test('closing another tab keeps the tab on screen, whatever the order', () {
    for (var len = 2; len <= 5; len++) {
      for (var selected = 0; selected < len; selected++) {
        for (var index = 0; index < len; index++) {
          if (index == selected) continue;
          final tabs = List.generate(len, (i) => 'tab $i');
          final shown = tabs[selected];
          tabs.removeAt(index);
          expect(tabs[selectedAfterRemove(index, selected, len)], shown,
              reason: 'tab $index of $len closed while $selected was shown');
        }
      }
    }
  });

  test('New tab closes by itself after a jump to an open PC', () {
    // A, B, New tab: B was picked. B stays.
    expect(selectedAfterRemove(2, 1, 3), 1);
  });

  test('a seat that ends by itself, last or in the middle', () {
    expect(selectedAfterRemove(2, 1, 3), 1); // A, B*, Casier
    expect(selectedAfterRemove(2, 1, 4), 1); // A, B*, Casier, C
    expect(selectedAfterRemove(0, 1, 3), 0); // Casier, B*, C
  });

  test('closing the tab on screen: as before', () {
    expect(selectedAfterRemove(2, 2, 3), 1);
    expect(selectedAfterRemove(1, 1, 3), 0);
    expect(selectedAfterRemove(0, 0, 1), 0);
  });
}
