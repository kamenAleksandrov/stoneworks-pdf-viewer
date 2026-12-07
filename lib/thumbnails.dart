import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'models.dart';
import 'pdf/page_render.dart';
import 'storage.dart';

/// Cover thumbnails cached as small PNGs in the app's data folder (the PDFs
/// themselves are never copied). Generated one at a time in the background.
class Thumbnails {
  final _ready = <String, ValueNotifier<File?>>{};
  final _queue = <Book>[];
  bool _working = false;

  Directory get _dir => Directory(p.join(appDataDir.path, 'thumbs'));
  File _file(Book b) {
    if (b.coverImage != null) return File(b.coverImage!);
    final page = b.coverPage > 0 ? '_p${b.coverPage}' : '';
    return File(p.join(_dir.path, '${b.id}_${b.fingerprint.substring(0, 8)}$page.png'));
  }

  PdfPage _coverOf(Book b, PdfDocument doc) => doc.pages[b.coverPage.clamp(0, doc.pages.length - 1)];

  /// Uses a copy of the image at [source] as the cover.
  Future<void> setCoverImage(Book book, String source) async {
    await _dir.create(recursive: true);
    final ext = p.extension(source).toLowerCase();
    // New name each time, so the image cache never shows the old cover.
    final dest = File(p.join(_dir.path, '${book.id}_cover_${DateTime.now().millisecondsSinceEpoch}$ext'));
    await File(source).copy(dest.path);
    _deleteCustom(book);
    book.coverImage = dest.path;
    invalidate(book);
  }

  /// Uses page [page] (0-based) of the PDF as the cover.
  void setCoverPage(Book book, int page) {
    _deleteCustom(book);
    book.coverImage = null;
    book.coverPage = page;
    invalidate(book);
  }

  /// Uses a copy of the image at [source] as a bookshelf's cover; null
  /// [source] goes back to showing the shelf's book covers.
  Future<void> setShelfCover(Collection shelf, String? source) async {
    final old = shelf.coverImage;
    if (old != null) {
      try {
        File(old).deleteSync();
      } catch (_) {}
    }
    shelf.coverImage = null;
    if (source == null) return;
    await _dir.create(recursive: true);
    final dest = File(
      p.join(_dir.path, 'shelf_${shelf.id}_${DateTime.now().millisecondsSinceEpoch}${p.extension(source).toLowerCase()}'),
    );
    await File(source).copy(dest.path);
    shelf.coverImage = dest.path;
  }

  void _deleteCustom(Book book) {
    final f = book.coverImage;
    if (f == null) return;
    try {
      File(f).deleteSync();
    } catch (_) {}
  }

  ValueListenable<File?> of(Book book) {
    return _ready.putIfAbsent(book.id, () {
      final n = ValueNotifier<File?>(null);
      final f = _file(book);
      if (f.existsSync()) {
        n.value = f;
      } else if (!book.missing) {
        _queue.add(book);
        _pump();
      }
      return n;
    });
  }

  /// Use an already-open document (cheaper than reopening the file).
  Future<void> ensureFromDocument(Book book, PdfDocument doc) async {
    final f = _file(book);
    if (f.existsSync() || doc.pages.isEmpty) return;
    await _write(book, _coverOf(book, doc));
  }

  void invalidate(Book book) {
    _ready.remove(book.id);
  }

  Future<void> _write(Book book, PdfPage page) async {
    final png = await renderThumbnailPng(page);
    if (png == null) return;
    await _dir.create(recursive: true);
    final f = _file(book);
    await f.writeAsBytes(png);
    final n = _ready[book.id];
    if (n != null) n.value = f;
  }

  Future<void> _pump() async {
    if (_working) return;
    _working = true;
    while (_queue.isNotEmpty) {
      final book = _queue.removeAt(0);
      PdfDocument? doc;
      try {
        doc = await PdfDocument.openFile(book.path);
        if (doc.pages.isNotEmpty) {
          if (book.pageCount == 0) book.pageCount = doc.pages.length;
          await _write(book, _coverOf(book, doc));
        }
      } catch (_) {
        // Unreadable or password-protected: the tile keeps its placeholder.
      } finally {
        await doc?.dispose();
      }
    }
    _working = false;
  }
}

final thumbnails = Thumbnails();
