import 'dart:ffi';
import 'dart:io';
import 'dart:ui';

import 'package:ffi/ffi.dart';
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium_bindings;
import 'package:pdfrx/pdfrx.dart';

// Finds where raster images sit on a page, so dark modes can leave photos and
// figures in their original colors. Runs on pdfrx's own PDFium worker isolate
// (PDFium is not thread-safe), talking to PDFium directly through FFI.

pdfium_bindings.PDFium? _pdfium;

/// PDFium bindings for use on pdfrx's worker isolate only.
pdfium_bindings.PDFium pdfiumLib(String? explicitPath) {
  return _pdfium ??= pdfium_bindings.PDFium(
    DynamicLibrary.open(explicitPath ?? (Platform.isWindows ? 'pdfium.dll' : 'libpdfium.so')),
  );
}

typedef _Req = ({int doc, int pageIndex, String? libPath});

/// Returns image rectangles normalized to 0..1 of the page (top-left origin).
Future<List<Rect>> loadImageRegions(PdfDocument document, int nativeDoc, int pageIndex) async {
  if (!(Platform.isWindows || Platform.isAndroid || Platform.isLinux)) return const [];
  final flat = await PdfrxEntryFunctions.instance.compute<_Req, List<double>>(_worker, (
    doc: nativeDoc,
    pageIndex: pageIndex,
    libPath: Pdfrx.pdfiumModulePath,
  ));
  return [for (var i = 0; i + 3 < flat.length; i += 4) Rect.fromLTRB(flat[i], flat[i + 1], flat[i + 2], flat[i + 3])];
}

List<double> _worker(_Req req) {
  final pdf = pdfiumLib(req.libPath);
  final page = pdf.FPDF_LoadPage(Pointer.fromAddress(req.doc), req.pageIndex);
  if (page.address == 0) return const [];
  final out = <double>[];
  final arena = Arena();
  try {
    final l = arena<Float>(), b = arena<Float>(), r = arena<Float>(), t = arena<Float>();
    final dx = arena<Int>(), dy = arena<Int>();
    final m = arena<pdfium_bindings.FS_MATRIX>();
    const size = 100000; // virtual device size used for normalization

    (double, double) toNorm(double x, double y) {
      pdf.FPDF_PageToDevice(page, 0, 0, size, size, 0, x, y, dx, dy);
      return (dx.value / size, dy.value / size);
    }

    void addRect(double x0, double y0, double x1, double y1) {
      final a = toNorm(x0, y0), c = toNorm(x1, y1);
      final rect = Rect.fromPoints(Offset(a.$1, a.$2), Offset(c.$1, c.$2));
      if (rect.width * rect.height < 0.0004) return; // ignore tiny icons/bullets
      out.addAll([rect.left, rect.top, rect.right, rect.bottom]);
    }

    // Walk objects, recursing into form XObjects whose children report
    // bounds in the form's own coordinate space.
    void walk(int count, pdfium_bindings.FPDF_PAGEOBJECT Function(int) get, List<double> mat, int depth) {
      for (var i = 0; i < count; i++) {
        final obj = get(i);
        if (obj.address == 0) continue;
        final type = pdf.FPDFPageObj_GetType(obj);
        if (type == pdfium_bindings.FPDF_PAGEOBJ_IMAGE) {
          if (pdf.FPDFPageObj_GetBounds(obj, l, b, r, t) == 0) continue;
          final pts = [
            _apply(mat, l.value, b.value),
            _apply(mat, r.value, t.value),
            _apply(mat, l.value, t.value),
            _apply(mat, r.value, b.value),
          ];
          final xs = pts.map((e) => e.$1), ys = pts.map((e) => e.$2);
          addRect(xs.reduce(_min), ys.reduce(_min), xs.reduce(_max), ys.reduce(_max));
        } else if (type == pdfium_bindings.FPDF_PAGEOBJ_FORM && depth < 6) {
          if (pdf.FPDFPageObj_GetMatrix(obj, m) == 0) continue;
          final fm = [m.ref.a, m.ref.b, m.ref.c, m.ref.d, m.ref.e, m.ref.f];
          walk(pdf.FPDFFormObj_CountObjects(obj), (j) => pdf.FPDFFormObj_GetObject(obj, j), _mul(fm, mat), depth + 1);
        }
      }
    }

    walk(pdf.FPDFPage_CountObjects(page), (i) => pdf.FPDFPage_GetObject(page, i), const [1, 0, 0, 1, 0, 0], 0);
  } finally {
    arena.releaseAll();
    pdf.FPDF_ClosePage(page);
  }
  return out;
}

double _min(double a, double b) => a < b ? a : b;
double _max(double a, double b) => a > b ? a : b;

(double, double) _apply(List<double> m, double x, double y) => (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);

/// Matrix product: first apply [a], then [b].
List<double> _mul(List<double> a, List<double> b) => [
  a[0] * b[0] + a[1] * b[2],
  a[0] * b[1] + a[1] * b[3],
  a[2] * b[0] + a[3] * b[2],
  a[2] * b[1] + a[3] * b[3],
  a[4] * b[0] + a[5] * b[2] + b[4],
  a[4] * b[1] + a[5] * b[3] + b[5],
];
