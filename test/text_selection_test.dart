import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_reader/reader/text_selection.dart';
import 'package:pdfrx/pdfrx.dart';

/// Lines of 10pt wide characters; the first line's box is y 690..700, the
/// next 670..680, and so on.
PdfPageText _page(int number, List<String> lines) {
  final rects = <PdfRect>[];
  for (final (n, line) in lines.indexed) {
    final top = 700.0 - n * 20;
    for (var i = 0; i < line.length; i++) {
      rects.add(PdfRect(i * 10.0, top, i * 10.0 + 10, top - 10));
    }
    if (n < lines.length - 1) rects.add(PdfRect(line.length * 10.0, top, line.length * 10.0, top - 10));
  }
  return PdfPageText(pageNumber: number, fullText: lines.join('\n'), charRects: rects, fragments: const []);
}

void main() {
  final pages = [
    _page(1, ['Hello brave world', 'Short', 'A much longer last line']),
    _page(2, <String>[]),
    _page(3, ['Third page']),
  ];
  late MouseTextSelection sel;
  setUp(() => sel = MouseTextSelection((i) async => pages[i]));
  PagePoint at(int page, double x, double y) => (page: page, point: PdfPoint(x, y));

  test('selects characters within a line, in either direction, before the text has loaded', () async {
    sel.select(at(0, 61, 695), at(0, 109, 695));
    expect(sel.isEmpty, isTrue);
    await pumpEventQueue();
    expect(await sel.text(), 'brave');
    expect(sel.rectsOn(0), [const PdfRect(60, 700, 110, 690)]);
    sel.select(at(0, 109, 695), at(0, 61, 695));
    expect(await sel.text(), 'brave');
  });

  test('dragging past the end of a short line stays on it', () async {
    sel.select(at(0, 121, 695), at(0, 160, 675));
    await pumpEventQueue();
    expect(await sel.text(), 'world\nShort');
    expect(sel.rectsOn(0).length, 2);
  });

  test('spans pages, including one without text', () async {
    sel.select(at(0, 191, 655), at(2, 49, 695));
    await pumpEventQueue();
    expect(await sel.text(), 'line\nThird');
    expect(sel.rectsOn(1), isEmpty);
    sel.clear();
    expect(await sel.text(), '');
  });

  test('double-click selects the word, only on text', () async {
    sel.textOf(0);
    await pumpEventQueue();
    expect(sel.selectWord(at(0, 85, 695)), isTrue);
    expect(await sel.text(), 'brave');
    expect(sel.selectWord(at(0, 400, 400)), isFalse);
  });
}
