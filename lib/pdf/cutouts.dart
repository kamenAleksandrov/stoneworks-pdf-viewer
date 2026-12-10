import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:pdfium_dart/pdfium_dart.dart' as pdfium_bindings;
import 'package:pdfrx/pdfrx.dart';

import 'image_regions.dart';

// Art with transparency (cut-out figures, soft shadows, fading edges). Where
// such an image ends can't be told from the finished page, so it is rendered
// on its own: once the page without it, and once only the image with its
// transparency. The page is recolored and the image laid over it unchanged.

/// The images of a page that may keep their colors.
class PageArt {
  const PageArt(this.plain, this.cutouts);

  /// Normalized rectangles of images without transparency.
  final List<Rect> plain;
  final PageCutouts? cutouts;
}

/// Pixels of part of a rendered page: [art] has only the cut-outs (BGRA, not
/// premultiplied), [page] everything else (BGRA).
typedef CutoutLayer = ({int left, int top, int width, int height, Uint8List art, Uint8List page});

class PageCutouts {
  PageCutouts(this._doc, this._page, this._ids, this._bounds);
  final int _doc;
  final int _page;

  /// Indexes into [pageLeaves].
  final List<int> _ids;

  /// Normalized box around all of them.
  final Rect _bounds;

  /// Renders the layers for a tile at ([x], [y]) of a page of [fullWidth] x
  /// [fullHeight] pixels; null if no cut-out touches it.
  Future<CutoutLayer?> render({
    required int x,
    required int y,
    required int width,
    required int height,
    required double fullWidth,
    required double fullHeight,
  }) async {
    final left = ((_bounds.left * fullWidth).floor() - 2 - x).clamp(0, width);
    final top = ((_bounds.top * fullHeight).floor() - 2 - y).clamp(0, height);
    final right = ((_bounds.right * fullWidth).ceil() + 2 - x).clamp(0, width);
    final bottom = ((_bounds.bottom * fullHeight).ceil() + 2 - y).clamp(0, height);
    final w = right - left, h = bottom - top;
    if (w <= 0 || h <= 0) return null;
    final (art, page) = await PdfrxEntryFunctions.instance.compute(_renderLayers, (
      doc: _doc,
      page: _page,
      ids: _ids,
      x: x + left,
      y: y + top,
      w: w,
      h: h,
      // Whole pixels, like pdfrx's own rendering, so the layers line up.
      fullW: fullWidth.toInt(),
      fullH: fullHeight.toInt(),
      libPath: Pdfrx.pdfiumModulePath,
    ));
    return (left: left, top: top, width: w, height: h, art: art, page: page);
  }
}

typedef _LayerReq = ({
  int doc,
  int page,
  List<int> ids,
  int x,
  int y,
  int w,
  int h,
  int fullW,
  int fullH,
  String? libPath,
});

(Uint8List, Uint8List) _renderLayers(_LayerReq q) {
  final pdf = pdfiumLib(q.libPath);
  final page = pdf.FPDF_LoadPage(Pointer.fromAddress(q.doc), q.page);
  if (page.address == 0) throw StateError('page');
  try {
    final leaves = pageLeaves(pdf, page);
    final ids = q.ids.toSet();
    for (final i in ids) {
      pdf.FPDFPageObj_SetIsActive(leaves[i].object, 0);
    }
    final rest = _render(pdf, page, q.x, q.y, q.w, q.h, q.fullW, q.fullH, 0xffffffff, pdfium_bindings.FPDF_ANNOT);
    for (var i = 0; i < leaves.length; i++) {
      pdf.FPDFPageObj_SetIsActive(leaves[i].object, ids.contains(i) ? 1 : 0);
    }
    final art = _render(pdf, page, q.x, q.y, q.w, q.h, q.fullW, q.fullH, 0, 0);
    return (art, rest);
  } finally {
    pdf.FPDF_ClosePage(page);
  }
}

Uint8List _render(
  pdfium_bindings.PDFium pdf,
  pdfium_bindings.FPDF_PAGE page,
  int x,
  int y,
  int w,
  int h,
  int fullW,
  int fullH,
  int background,
  int flags,
) {
  final bmp = pdf.FPDFBitmap_CreateEx(w, h, pdfium_bindings.FPDFBitmap_BGRA, nullptr, 0);
  if (bmp.address == 0) throw StateError('bitmap');
  try {
    pdf.FPDFBitmap_FillRect(bmp, 0, 0, w, h, background);
    pdf.FPDF_RenderPageBitmap(bmp, page, -x, -y, fullW, fullH, 0, flags);
    final stride = pdf.FPDFBitmap_GetStride(bmp);
    final px = pdf.FPDFBitmap_GetBuffer(bmp).cast<Uint8>().asTypedList(stride * h);
    if (stride == w * 4) return Uint8List.fromList(px);
    final out = Uint8List(w * h * 4);
    for (var r = 0; r < h; r++) {
      out.setRange(r * w * 4, (r + 1) * w * 4, px, r * stride);
    }
    return out;
  } finally {
    pdf.FPDFBitmap_Destroy(bmp);
  }
}

/// Looks at each image of a page by itself to find the cut-outs.
Future<PageArt> loadPageArt(int nativeDoc, int pageIndex) async {
  final (plain, ids, b) = await PdfrxEntryFunctions.instance.compute(_findArt, (
    doc: nativeDoc,
    page: pageIndex,
    libPath: Pdfrx.pdfiumModulePath,
  ));
  return PageArt(
    [for (var i = 0; i + 3 < plain.length; i += 4) Rect.fromLTRB(plain[i], plain[i + 1], plain[i + 2], plain[i + 3])],
    ids.isEmpty ? null : PageCutouts(nativeDoc, pageIndex, ids, Rect.fromLTRB(b[0], b[1], b[2], b[3])),
  );
}

(List<double>, List<int>, List<double>) _findArt(({int doc, int page, String? libPath}) q) {
  const maxImages = 60; // pages made of countless snippets: don't examine them all
  final pdf = pdfiumLib(q.libPath);
  final page = pdf.FPDF_LoadPage(Pointer.fromAddress(q.doc), q.page);
  if (page.address == 0) throw StateError('page');
  final plain = <double>[];
  final ids = <int>[];
  Rect? bounds;
  try {
    final aspect = pdf.FPDF_GetPageHeight(page) / pdf.FPDF_GetPageWidth(page);
    final leaves = pageLeaves(pdf, page);
    final texts = [
      for (final o in leaves)
        if (o.isText && !o.rect.isEmpty) o.rect,
    ];
    for (final o in leaves) {
      pdf.FPDFPageObj_SetIsActive(o.object, 0);
    }
    var examined = 0;
    for (final (i, o) in leaves.indexed) {
      if (!o.isImage || !o.big) continue;
      final r = o.rect.intersect(const Rect.fromLTRB(0, 0, 1, 1));
      if (r.width <= 0 || r.height <= 0) continue;
      var kind = ImageKind.plain;
      if (examined++ < maxImages) {
        // About 200 pixels along the image's longer side.
        final fullW = (200 / math.max(r.width, r.height * aspect)).clamp(200, 4000).round();
        final fullH = (fullW * aspect).round();
        final x = (r.left * fullW).floor(), y = (r.top * fullH).floor();
        final w = math.max(1, (r.right * fullW).ceil() - x), h = math.max(1, (r.bottom * fullH).ceil() - y);
        pdf.FPDFPageObj_SetIsActive(o.object, 1);
        final px = _render(pdf, page, x, y, w, h, fullW, fullH, 0, 0);
        pdf.FPDFPageObj_SetIsActive(o.object, 0);
        kind = classifyImage(px, w, h, [
          for (final t in texts)
            if (t.overlaps(r)) Rect.fromLTRB(t.left * fullW - x, t.top * fullH - y, t.right * fullW - x, t.bottom * fullH - y),
        ], coversPage: r.width * r.height > 0.8);
      }
      switch (kind) {
        case ImageKind.plain:
          plain.addAll([o.rect.left, o.rect.top, o.rect.right, o.rect.bottom]);
        case ImageKind.cutout:
          ids.add(i);
          bounds = bounds?.expandToInclude(r) ?? r;
        case ImageKind.page:
      }
    }
  } finally {
    pdf.FPDF_ClosePage(page);
  }
  final b = bounds ?? Rect.zero;
  return (plain, ids, [b.left, b.top, b.right, b.bottom]);
}

enum ImageKind {
  /// No transparency: judged from the finished page, like scans and photos.
  plain,

  /// Art with transparency, or without it but sure to be a picture: keeps
  /// its colors.
  cutout,

  /// Has transparency but belongs to the page (paper texture behind text,
  /// lettering or ornaments in one dark color): recolored with it.
  page,
}

/// Judges an image from [px], the image alone on a transparent background
/// (BGRA). [text] has the boxes of text near it, in pixels; [coversPage] is
/// true for images that may be a scan of the page.
ImageKind classifyImage(Uint8List px, int w, int h, List<Rect> text, {bool coversPage = false}) {
  // Only the part that is drawn at all counts (images are often clipped).
  var x0 = w, y0 = h, x1 = -1, y1 = -1;
  var drawn = 0, solid = 0, strongest = 0;
  for (var y = 0, o = 3; y < h; y++) {
    for (var x = 0; x < w; x++, o += 4) {
      final a = px[o];
      if (a < 10) continue;
      drawn++;
      if (a > 245) solid++;
      if (a > strongest) strongest = a;
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
    }
  }
  if (drawn == 0) return ImageKind.page;
  // The outermost pixels are only partly covered by a plain image too.
  final inner = math.max(0, x1 - x0 - 1) * math.max(0, y1 - y0 - 1);
  final opaque = solid >= inner * 0.97;
  if (opaque && coversPage) return ImageKind.plain;

  int textArea() {
    var covered = 0;
    for (final t in text) {
      for (var y = t.top.floor().clamp(0, h); y < t.bottom.ceil().clamp(0, h); y++) {
        for (var x = t.left.floor().clamp(0, w); x < t.right.ceil().clamp(0, w); x++) {
          if (px[(y * w + x) * 4 + 3] > 128) covered++;
        }
      }
    }
    return covered;
  }

  if (opaque) {
    // A picture in pale or gray tones (sepia maps, pencil shading) looks like
    // paper by its colors alone. Unlike paper, scans and diagrams it has many
    // in-between tones; on a white background it is left to the renderer,
    // which removes the white.
    var mid = 0, edge = 0, whiteEdge = 0;
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        final o = (y * w + x) * 4;
        if (px[o + 3] < 128) continue;
        final l = (px[o + 2] * 77 + px[o + 1] * 150 + px[o] * 29) >> 8;
        if (l > 60 && l < 200) mid++;
        if (x < x0 + 3 || x > x1 - 3 || y < y0 + 3 || y > y1 - 3) {
          edge++;
          if (l > 232) whiteEdge++;
        }
      }
    }
    final picture = mid > drawn * 0.25 && whiteEdge < edge * 0.3 && textArea() < drawn * 0.1;
    return picture ? ImageKind.cutout : ImageKind.plain;
  }

  var n = 0, light = 0, colorful = 0;
  var sum = 0.0, squares = 0.0;
  final visible = math.max(10, strongest ~/ 2);
  for (var o = 0; o < w * h * 4; o += 4) {
    if (px[o + 3] < visible) continue;
    final b = px[o], g = px[o + 1], r = px[o + 2];
    final l = (r * 77 + g * 150 + b * 29) >> 8;
    n++;
    sum += l;
    squares += l * l;
    if (l > 178) light++;
    if (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b)) > 50) colorful++;
  }
  final mean = sum / n;
  final spread = math.sqrt(math.max(0, squares / n - mean * mean));
  if (colorful > n * 0.06) return ImageKind.cutout;
  // One dark color at full strength: lettering, ornaments, line art. (Soft
  // shadows don't reach full strength and stay shadows; a figure in black is
  // neither flat nor made of thin lines.)
  if (mean < 70 && spread < 15 && strongest > 245 && (spread < 3 || !_hasBody(px, w, h, drawn))) {
    return ImageKind.page;
  }
  if (light > n * 0.55) {
    if (spread < 22) return ImageKind.page;
    // Pale and uneven: bones and marble, or parchment with text on it.
    if (textArea() > n * 0.1) return ImageKind.page;
  }
  return ImageKind.cutout;
}

/// Whether a good part of the image lies well inside solid areas.
bool _hasBody(Uint8List px, int w, int h, int drawn) {
  const r = 5;
  bool solid(int x, int y) => px[(y * w + x) * 4 + 3] > 245;
  var inside = 0;
  for (var y = r; y < h - r; y++) {
    for (var x = r; x < w - r; x++) {
      if (solid(x, y) && solid(x - r, y) && solid(x + r, y) && solid(x, y - r) && solid(x, y + r)) inside++;
    }
  }
  return inside > drawn * 0.4;
}

/// [src] (a rendered tile [w] wide, BGRA) with the cut-outs taken out.
Uint8List withoutCutouts(Uint8List src, int w, CutoutLayer layer) {
  final out = Uint8List.fromList(src);
  for (var y = 0, i = 0; y < layer.height; y++) {
    var o = ((y + layer.top) * w + layer.left) * 4;
    for (var x = 0; x < layer.width; x++, i += 4, o += 4) {
      if (layer.art[i + 3] == 0) continue;
      out[o] = layer.page[i];
      out[o + 1] = layer.page[i + 1];
      out[o + 2] = layer.page[i + 2];
    }
  }
  return out;
}

/// Lays the cut-outs over [out], the recolored page without them (RGBA).
/// [src] is the page as it should look (BGRA): it tells where something else
/// is drawn over the art. Text there keeps its color, so it stays readable on
/// the art; a box that hides the art stays recolored.
void placeCutouts(Uint8List out, Uint8List src, int w, CutoutLayer layer) {
  final lw = layer.width, lh = layer.height, art = layer.art, page = layer.page;
  final n = lw * lh;
  // How far the finished page is from "art over the rest", 0..255.
  final over = Uint8List(n);
  // Distance to the nearest pixel that isn't hidden art (0: not hidden).
  final depth = Uint16List(n);
  for (var i = 0, p = 0; i < n; i++, p += 4) {
    final a = art[p + 3];
    if (a == 0) continue;
    final o = ((i ~/ lw + layer.top) * w + i % lw + layer.left) * 4;
    var d = 0, hidden = 0;
    for (var c = 0; c < 3; c++) {
      final mixed = (art[p + c] * a + page[p + c] * (255 - a)) ~/ 255;
      d = math.max(d, (src[o + c] - mixed).abs());
      hidden = math.max(hidden, (src[o + c] - page[p + c]).abs());
    }
    over[i] = ((d - 10) * 10).clamp(0, 255);
    if (hidden <= 6 && d > 10) depth[i] = 0xffff;
  }
  // Boxes are thick, letters are thin: keep only hidden areas connected to a
  // spot that is far from the area's edge.
  for (var i = 0; i < n; i++) {
    if (depth[i] == 0) continue;
    final x = i % lw;
    final m = math.min(x > 0 ? depth[i - 1] : 0, i >= lw ? depth[i - lw] : 0);
    depth[i] = math.min(m + 1, 0xfffe);
  }
  final thick = math.max(6, w ~/ 80);
  final box = Uint8List(n);
  final stack = <int>[];
  for (var i = n - 1; i >= 0; i--) {
    if (depth[i] == 0) continue;
    final x = i % lw;
    final m = math.min(x < lw - 1 ? depth[i + 1] : 0, i + lw < n ? depth[i + lw] : 0);
    if (m + 1 < depth[i]) depth[i] = m + 1;
    if (depth[i] > thick) {
      box[i] = 1;
      stack.add(i);
    }
  }
  while (stack.isNotEmpty) {
    final i = stack.removeLast();
    final x = i % lw;
    for (final j in [if (x > 0) i - 1, if (x < lw - 1) i + 1, if (i >= lw) i - lw, if (i + lw < n) i + lw]) {
      if (depth[j] == 0 || box[j] == 1) continue;
      box[j] = 1;
      stack.add(j);
    }
  }
  for (var i = 0, p = 0; i < n; i++, p += 4) {
    final a = art[p + 3];
    if (a == 0 || box[i] == 1) continue;
    final o = ((i ~/ lw + layer.top) * w + i % lw + layer.left) * 4;
    final t = over[i];
    for (var c = 0; c < 3; c++) {
      final top = (art[p + c] * (255 - t) + src[o + c] * t) ~/ 255;
      final k = o + 2 - c; // BGR to RGB
      out[k] = (top * a + out[k] * (255 - a)) ~/ 255;
    }
  }
}
