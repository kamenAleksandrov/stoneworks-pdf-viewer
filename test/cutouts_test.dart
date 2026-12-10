import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_reader/pdf/cutouts.dart';

/// An image from (gray, alpha) per pixel.
Uint8List image(int w, int h, (int, int) Function(int x, int y) at) {
  final px = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    final (g, a) = at(i % w, i ~/ w);
    px.setRange(i * 4, i * 4 + 4, [g, g, g, a]);
  }
  return px;
}

void main() {
  const w = 100, h = 100;
  bool disc(int x, int y) => (x - 50) * (x - 50) + (y - 50) * (y - 50) < 1600;
  ImageKind kind((int, int) Function(int, int) at, {List<Rect> text = const [], bool coversPage = false}) =>
      classifyImage(image(w, h, at), w, h, text, coversPage: coversPage);

  test('pale cut-out art is kept, parchment behind text is not', () {
    (int, int) bones(int x, int y) => (x % 10 < 3 ? 90 : 230, disc(x, y) ? 255 : 0);
    expect(kind(bones), ImageKind.cutout);
    expect(kind(bones, text: const [Rect.fromLTWH(20, 30, 60, 30)]), ImageKind.page);
    expect(kind((x, y) => (235, disc(x, y) ? 255 : 0)), ImageKind.page);
  });

  test('dark lettering follows the text color, dark figures and shadows do not', () {
    expect(kind((x, y) => (10 + x % 12, x % 20 < 4 ? 255 : 0)), ImageKind.page);
    expect(kind((x, y) => (10 + x % 30, disc(x, y) ? 255 : 0)), ImageKind.cutout);
    expect(kind((x, y) => (0, disc(x, y) ? 120 : 0)), ImageKind.cutout);
  });

  test('images without transparency: shaded pictures are kept, scans are left to the renderer', () {
    expect(kind((x, y) => (110 + x, 255)), ImageKind.cutout);
    expect(kind((x, y) => (110 + x, 255), coversPage: true), ImageKind.plain);
    expect(kind((x, y) => (y % 10 < 2 ? 20 : 250, 255)), ImageKind.plain);
  });

  test('art is laid over the recolored page; text on it and boxes over it are respected', () {
    const n = 60;
    // Half-transparent gray art over a white page that became black.
    final art = image(n, n, (x, y) => (100, 128));
    bool box(int x, int y) => x < 30 && y < 30;
    bool letter(int x, int y) => x == 45;
    final page = image(n, n, (x, y) => (box(x, y) ? 200 : letter(x, y) ? 0 : 255, 255));
    final src = image(n, n, (x, y) => (box(x, y) ? 200 : letter(x, y) ? 0 : 177, 255));
    final out = image(n, n, (x, y) => (box(x, y) ? 40 : letter(x, y) ? 255 : 0, 255));
    placeCutouts(out, src, n, (left: 0, top: 0, width: n, height: n, art: art, page: page));
    int at(int x, int y) => out[(y * n + x) * 4];
    expect(at(50, 50), closeTo(50, 1)); // half art, half the new background
    expect(at(10, 10), 40); // the box hides the art: stays recolored
    expect(at(45, 50), closeTo(127, 1)); // half the original black, half the new text color
  });
}
