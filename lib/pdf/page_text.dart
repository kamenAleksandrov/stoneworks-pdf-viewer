import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:pdfrx/pdfrx.dart';

import 'image_regions.dart';

// Plain page text for the library-wide search index. One call fetches the
// text of a batch of pages on pdfrx's PDFium worker isolate with a single
// FPDFText_GetText per page (no per-character boxes, unlike
// PdfPage.loadText), so indexing a whole book is cheap.

typedef _Req = ({int doc, int from, int to, String? libPath});

/// Text of pages [from] (inclusive) to [to] (exclusive), 0-based. [nativeDoc]
/// comes from [PdfDocument.useNativeDocumentHandle]; pass 0 to fall back to
/// pdfrx's slower per-page loader.
Future<List<String>> loadPagesText(PdfDocument doc, int nativeDoc, int from, int to) async {
  if (nativeDoc != 0 && (Platform.isWindows || Platform.isAndroid || Platform.isLinux)) {
    return PdfrxEntryFunctions.instance.compute<_Req, List<String>>(_worker, (
      doc: nativeDoc,
      from: from,
      to: to,
      libPath: Pdfrx.pdfiumModulePath,
    ));
  }
  final out = <String>[];
  for (var i = from; i < to; i++) {
    try {
      final page = doc.pages[i];
      if (!page.isLoaded) await page.ensureLoaded();
      out.add((await page.loadText())?.fullText ?? '');
    } catch (_) {
      out.add('');
    }
  }
  return out;
}

List<String> _worker(_Req req) {
  final pdf = pdfiumLib(req.libPath);
  final out = <String>[];
  for (var i = req.from; i < req.to; i++) {
    final page = pdf.FPDF_LoadPage(Pointer.fromAddress(req.doc), i);
    if (page.address == 0) {
      out.add('');
      continue;
    }
    final textPage = pdf.FPDFText_LoadPage(page);
    try {
      if (textPage.address == 0) {
        out.add('');
        continue;
      }
      final count = pdf.FPDFText_CountChars(textPage);
      if (count <= 0) {
        out.add('');
        continue;
      }
      final buf = malloc<UnsignedShort>(count + 1);
      try {
        final n = pdf.FPDFText_GetText(textPage, 0, count, buf); // includes the terminator
        final units = buf.cast<Uint16>().asTypedList(n > 0 ? n - 1 : 0);
        out.add(String.fromCharCodes(units));
      } finally {
        malloc.free(buf);
      }
    } finally {
      if (textPage.address != 0) pdf.FPDFText_ClosePage(textPage);
      pdf.FPDF_ClosePage(page);
    }
  }
  return out;
}
