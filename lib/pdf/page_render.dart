import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pdfrx/pdfrx.dart';

import 'cutouts.dart';

const fullPage = Rect.fromLTRB(0, 0, 1, 1);

/// Renders [crop] (normalized 0..1 page rect) of [page] at [widthPx] pixels wide.
///
/// With [colors] = (background, text) the page is recolored: white maps to the
/// background, black to the text color, and hues are kept so colored text and
/// links stay recognisable. [images] (normalized page rects of image objects)
/// that look like art keep their original colors; see [_recolor]. [cutouts]
/// (art with transparency) is laid over the recolored page as it is.
Future<ui.Image?> renderPage(
  PdfPage page, {
  required int widthPx,
  Rect crop = fullPage,
  (Color, Color)? colors,
  List<Rect> images = const [],
  List<Rect> text = const [],
  PageCutouts? cutouts,
  PdfPageRenderCancellationToken? cancel,
}) async {
  final fullW = widthPx / crop.width;
  final fullH = fullW * page.height / page.width;
  final x = (crop.left * fullW).round();
  final y = (crop.top * fullH).round();
  final h = (crop.height * fullH).round();
  if (widthPx <= 0 || h <= 0) return null;

  final img = await page.render(
    x: x,
    y: y,
    width: widthPx,
    height: h,
    fullWidth: fullW,
    fullHeight: fullH,
    backgroundColor: 0xffffffff,
    annotationRenderingMode: PdfAnnotationRenderingMode.annotationAndForms,
    cancellationToken: cancel,
  );
  if (img == null) return null;
  final w = img.width, hh = img.height;
  Uint8List pixels;
  ui.PixelFormat format;
  try {
    if (colors == null) {
      pixels = Uint8List.fromList(img.pixels);
      format = ui.PixelFormat.bgra8888;
    } else {
      // Keep-rects in pixel coordinates of the rendered tile.
      final keepPx = Int32List(images.length * 4);
      for (var i = 0; i < images.length; i++) {
        final r = images[i];
        keepPx[i * 4] = (r.left * fullW - x).floor();
        keepPx[i * 4 + 1] = (r.top * fullH - y).floor();
        keepPx[i * 4 + 2] = (r.right * fullW - x).ceil();
        keepPx[i * 4 + 3] = (r.bottom * fullH - y).ceil();
      }
      final textPx = Int32List(text.length * 4);
      for (var i = 0; i < text.length; i++) {
        final r = text[i];
        textPx[i * 4] = (r.left * fullW - x).floor() - 1;
        textPx[i * 4 + 1] = (r.top * fullH - y).floor() - 1;
        textPx[i * 4 + 2] = (r.right * fullW - x).ceil() + 1;
        textPx[i * 4 + 3] = (r.bottom * fullH - y).ceil() + 1;
      }
      final src = Uint8List.fromList(img.pixels);
      final bg = colors.$1.toARGB32(), fg = colors.$2.toARGB32();
      final layer = await cutouts?.render(x: x, y: y, width: w, height: hh, fullWidth: fullW, fullHeight: fullH);
      pixels = await Isolate.run(() {
        if (layer == null) return _recolor(src, w, hh, bg, fg, keepPx, textPx);
        // Recolor the page as it is without the cut-outs, then put them back.
        final out = _recolor(withoutCutouts(src, w, layer), w, hh, bg, fg, keepPx, textPx);
        placeCutouts(out, src, w, layer);
        return out;
      });
      format = ui.PixelFormat.rgba8888;
    }
  } finally {
    img.dispose();
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(pixels, w, hh, format, completer.complete);
  return completer.future;
}

/// Recolors a rendered page (BGRA in, RGBA out).
///
/// 1. Each image area in [images] is classified from its own pixels: "art"
///    (photos, illustrations) is kept as-is, while "paper" (scans, parchment
///    textures, line drawings on white) is recolored like the rest of the page.
///    Near-white surroundings connected to the edge of a kept image (white
///    boxes, transparent cut-outs rendered on white) are recolored too.
/// 2. The page background is detected: on a light page, light maps to the
///    theme background and dark to the text color; on a page that is already
///    dark the mapping is not inverted, so dark pages stay dark.
Uint8List _recolor(Uint8List src, int w, int h, int bg, int fg, Int32List images, Int32List text) {
  final n = w * h;
  // 0 = recolor, 1 = keep original pixel, 2 = recolor (white surroundings of
  // a kept image, found by flood fill: edges next to these get de-fringed).
  final mask = Uint8List(n);

  int lum(int o) => (src[o + 2] * 77 + src[o + 1] * 150 + src[o] * 29) >> 8;
  int chroma(int o) {
    final b = src[o], g = src[o + 1], r = src[o + 2];
    final mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
    return mx - mn;
  }

  for (var i = 0; i < images.length; i += 4) {
    final x0 = images[i].clamp(0, w), y0 = images[i + 1].clamp(0, h);
    final x1 = images[i + 2].clamp(0, w), y1 = images[i + 3].clamp(0, h);
    if (x1 - x0 < 4 || y1 - y0 < 4) continue;

    // Classify from a sample of the image's pixels.
    var count = 0, light = 0, colorful = 0;
    final step = (((x1 - x0) * (y1 - y0)) ~/ 40000).clamp(1, 16);
    for (var y = y0; y < y1; y += step) {
      for (var x = x0; x < x1; x += step) {
        final o = (y * w + x) * 4;
        final l = lum(o);
        count++;
        if (l > 178) light++;
        if (l > 25 && l < 242 && chroma(o) > 50) colorful++;
      }
    }
    final paperLike = light > count * 0.55 && colorful < count * 0.06;
    if (paperLike) continue;

    for (var y = y0; y < y1; y++) {
      mask.fillRange(y * w + x0, y * w + x1, 1);
    }

    // Flood-fill near-white pixels reachable from the image's edges back to
    // "recolor", removing white boxes around cut-out illustrations.
    bool whiteish(int idx) {
      final o = idx * 4;
      return lum(o) > 232 && chroma(o) < 16;
    }

    final stack = <int>[];
    void seed(int x, int y) {
      final idx = y * w + x;
      if (mask[idx] == 1 && whiteish(idx)) {
        mask[idx] = 2;
        stack.add(idx);
      }
    }

    for (var x = x0; x < x1; x++) {
      seed(x, y0);
      seed(x, y1 - 1);
    }
    for (var y = y0; y < y1; y++) {
      seed(x0, y);
      seed(x1 - 1, y);
    }
    while (stack.isNotEmpty) {
      final idx = stack.removeLast();
      final x = idx % w, y = idx ~/ w;
      if (x > x0) seed(x - 1, y);
      if (x < x1 - 1) seed(x + 1, y);
      if (y > y0) seed(x, y - 1);
      if (y < y1 - 1) seed(x, y + 1);
    }
  }

  // Text lying inside an image's rectangle but on the page background (labels
  // next to cut-out art, captions on white boxes) is recolored like other text.
  // Text printed over the picture itself is left alone.
  for (var i = 0; i < text.length; i += 4) {
    final x0 = text[i].clamp(0, w), y0 = text[i + 1].clamp(0, h);
    final x1 = text[i + 2].clamp(0, w), y1 = text[i + 3].clamp(0, h);
    var total = 0, kept = 0;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        total++;
        if (mask[y * w + x] == 1) kept++;
      }
    }
    if (kept == 0 || total - kept < total * 0.2) continue;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final idx = y * w + x;
        if (mask[idx] == 1 && chroma(idx * 4) < 48) mask[idx] = 0;
      }
    }
  }

  // Soft edges: kept pixels within a few pixels of removed white surroundings
  // are partly white (anti-aliasing, glows, JPEG halos). Treat white as
  // transparency there and composite over the theme background instead.
  final fringe = Uint8List(n); // distance (1..radius) from removed white
  final radius = (w ~/ 300).clamp(2, 6);
  var layer = <int>[];
  for (var i = 0; i < n; i++) {
    if (mask[i] != 1) continue;
    final x = i % w;
    if ((x > 0 && mask[i - 1] == 2) ||
        (x < w - 1 && mask[i + 1] == 2) ||
        (i >= w && mask[i - w] == 2) ||
        (i + w < n && mask[i + w] == 2)) {
      fringe[i] = 1;
      layer.add(i);
    }
  }
  for (var d = 2; d <= radius && layer.isNotEmpty; d++) {
    final next = <int>[];
    void visit(int j) {
      if (mask[j] == 1 && fringe[j] == 0) {
        fringe[j] = d;
        next.add(j);
      }
    }

    for (final i in layer) {
      final x = i % w;
      if (x > 0) visit(i - 1);
      if (x < w - 1) visit(i + 1);
      if (i >= w) visit(i - w);
      if (i + w < n) visit(i + w);
    }
    layer = next;
  }

  // Page background: the most common brightness among recolored pixels.
  final hist = List<int>.filled(8, 0);
  for (var i = 0; i < n; i += 7) {
    if (mask[i] != 1) hist[lum(i * 4) >> 5]++;
  }
  var dominant = 7;
  for (var b = 0; b < 8; b++) {
    if (hist[b] > hist[dominant]) dominant = b;
  }
  final darkPage = dominant <= 3;

  // Stretch brightness so the page's own paper color becomes exactly the
  // theme background (off-white scans and parchment, or dark-gray pages).
  var paperSum = 0, paperCount = 0;
  for (var i = 0; i < n; i += 7) {
    if (mask[i] == 1) continue;
    final l = lum(i * 4);
    if (l >> 5 == dominant) {
      paperSum += l;
      paperCount++;
    }
  }
  final paper = paperCount == 0 ? (darkPage ? 0 : 255) : paperSum ~/ paperCount;
  final remap = Uint8List(256);
  for (var l = 0; l < 256; l++) {
    final v = darkPage
        ? (paper >= 250 ? l : ((l - paper) * 255) ~/ (255 - paper))
        : (paper <= 5 ? l : (l * 255) ~/ paper);
    remap[l] = v.clamp(0, 255);
  }

  // Lookup tables: luminance (0..255) -> base value minus luminance.
  final bgR = (bg >> 16) & 255, bgG = (bg >> 8) & 255, bgB = bg & 255;
  final fgR = (fg >> 16) & 255, fgG = (fg >> 8) & 255, fgB = fg & 255;
  // Light page: white -> bg, black -> fg. Dark page: black -> bg, white -> fg.
  final fromR = darkPage ? bgR : fgR, toR = darkPage ? fgR : bgR;
  final fromG = darkPage ? bgG : fgG, toG = darkPage ? fgG : bgG;
  final fromB = darkPage ? bgB : fgB, toB = darkPage ? fgB : bgB;
  final lr = Int32List(256), lg = Int32List(256), lb = Int32List(256);
  for (var l = 0; l < 256; l++) {
    lr[l] = fromR + ((toR - fromR) * l) ~/ 255 - l;
    lg[l] = fromG + ((toG - fromG) * l) ~/ 255 - l;
    lb[l] = fromB + ((toB - fromB) * l) ~/ 255 - l;
  }

  // What pure white turns into (for de-fringing kept images).
  final whiteR = lr[255] + 255, whiteG = lg[255] + 255, whiteB = lb[255] + 255;

  final out = Uint8List(src.length);
  for (var i = 0, o = 0; i < n; i++, o += 4) {
    final b = src[o], g = src[o + 1], r = src[o + 2];
    if (mask[i] == 1) {
      final d = fringe[i];
      if (d == 0) {
        out[o] = r;
        out[o + 1] = g;
        out[o + 2] = b;
      } else {
        // c = a*C + (1-a)*white, with the least opacity that explains c:
        // (1-a) = min(c)/255. Re-composite onto what white becomes.
        final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
        final t = mn * (d == 1 ? radius : radius + 1 - d) ~/ radius; // 0..255
        out[o] = (r + ((whiteR - 255) * t) ~/ 255).clamp(0, 255);
        out[o + 1] = (g + ((whiteG - 255) * t) ~/ 255).clamp(0, 255);
        out[o + 2] = (b + ((whiteB - 255) * t) ~/ 255).clamp(0, 255);
      }
      out[o + 3] = 255;
      continue;
    }
    // out = base(luma) + (channel - luma): maps luminance, keeps chroma.
    // Faint tints (paper, parchment) fade out; strong colors (red text,
    // blue links) keep their hue.
    final l0 = (r * 77 + g * 150 + b * 29) >> 8;
    final l = remap[l0];
    final mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
    final ch = mx - mn;
    int nr, ng, nb;
    // Chroma kept: full for strong colors, none for faint tints (< 32).
    final k = ch >= 64 ? 32 : (ch <= 32 ? 0 : ch - 32);
    nr = lr[l] + l + ((r - l0) * k >> 5);
    ng = lg[l] + l + ((g - l0) * k >> 5);
    nb = lb[l] + l + ((b - l0) * k >> 5);
    out[o] = nr < 0 ? 0 : (nr > 255 ? 255 : nr);
    out[o + 1] = ng < 0 ? 0 : (ng > 255 ? 255 : ng);
    out[o + 2] = nb < 0 ? 0 : (nb > 255 ? 255 : nb);
    out[o + 3] = 255;
  }
  return out;
}

/// Finds the content box of a page (for automatic margin cropping) by
/// rendering a small thumbnail and looking for ink.
Future<Rect> detectContentBounds(PdfPage page) async {
  const w = 160;
  final h = (w * page.height / page.width).round().clamp(1, 2000);
  final img = await page.render(
    width: w,
    height: h,
    fullWidth: w.toDouble(),
    fullHeight: h.toDouble(),
    backgroundColor: 0xffffffff,
  );
  if (img == null) return fullPage;
  final px = img.pixels;
  try {
    final rows = List<int>.filled(h, 0), cols = List<int>.filled(w, 0);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        final l = (px[o + 2] * 77 + px[o + 1] * 150 + px[o] * 29) >> 8;
        if (l < 215) {
          rows[y]++;
          cols[x]++;
        }
      }
    }
    // Need at least 2 ink pixels in a row/column, so scan specks don't count.
    int first(List<int> a) => a.indexWhere((v) => v >= 2);
    int last(List<int> a) => a.lastIndexWhere((v) => v >= 2);
    final top = first(rows), bottom = last(rows), left = first(cols), right = last(cols);
    if (top < 0 || left < 0) return fullPage; // blank page
    const pad = 0.015;
    final r = Rect.fromLTRB(
      (left / w - pad).clamp(0.0, 1.0),
      (top / h - pad).clamp(0.0, 1.0),
      ((right + 1) / w + pad).clamp(0.0, 1.0),
      ((bottom + 1) / h + pad).clamp(0.0, 1.0),
    );
    if (r.width < 0.15 || r.height < 0.1) return fullPage;
    return r;
  } finally {
    img.dispose();
  }
}

/// Renders a small cover image (original colors) as PNG bytes.
Future<Uint8List?> renderThumbnailPng(PdfPage page, {int width = 240}) async {
  final image = await renderPage(page, widthPx: width);
  if (image == null) return null;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Character boxes (normalized 0..1) that overlap any of [images], so text
/// placed next to or on top of a picture can be told apart from the picture.
List<Rect> textNearImages(PdfPageText text, PdfPage page, List<Rect> images) {
  if (images.isEmpty) return const [];
  final out = <Rect>[];
  for (final c in text.charRects) {
    final r = c.toRect(page: page);
    if (r.width <= 0 || r.height <= 0) continue;
    final n = Rect.fromLTRB(r.left / page.width, r.top / page.height, r.right / page.width, r.bottom / page.height);
    if (images.any((im) => im.overlaps(n))) out.add(n);
  }
  return out;
}
