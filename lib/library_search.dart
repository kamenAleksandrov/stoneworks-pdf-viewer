import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'library_store.dart';
import 'models.dart';
import 'pdf/page_text.dart';
import 'settings.dart';
import 'storage.dart';

/// One occurrence of the query in a book.
class LibraryHit {
  const LibraryHit(this.page, this.nth, this.snippet, this.matchStart, this.matchLength);

  /// 0-based page index.
  final int page;

  /// Which occurrence on the page it is (0-based), to pick the same one in
  /// the reader.
  final int nth;
  final String snippet;
  final int matchStart;
  final int matchLength;
}

class BookHits {
  BookHits(this.book, this.count, this.hits);
  final Book book;

  /// All occurrences in the book; [hits] may hold fewer (see
  /// [LibrarySearch.maxHitsPerBook]).
  final int count;
  final List<LibraryHit> hits;
}

/// What a search over some books would involve, so the screen can warn
/// before a long first-time indexing run.
class SearchPlan {
  SearchPlan(this.ready, this.toIndex, this.unavailable, this.pagesToIndex);

  /// Books whose text is already indexed: searching them is quick.
  final List<Book> ready;

  /// Books that must be read through once before they can be searched.
  final List<Book> toIndex;

  /// Missing files.
  final List<Book> unavailable;

  /// Estimate (page counts are unknown for books never opened).
  final int pagesToIndex;

  /// Indexing this much takes long enough to ask first.
  bool get isBig => pagesToIndex > LibrarySearch.askAbovePages || toIndex.length > LibrarySearch.askAboveBooks;
}

/// Full-text search across the library.
///
/// The text of each book is extracted once and kept, compressed, in the app's
/// data folder (keyed by the file's fingerprint, so a moved file keeps its
/// index). Later searches only read those small files, one book at a time on
/// a background isolate. Indexing reads a few pages at a time on PDFium's
/// worker, so an open book keeps rendering in between, and it can be
/// cancelled at any point; finished books stay indexed.
class LibrarySearch extends ChangeNotifier {
  // ---- Guardrails --------------------------------------------------------
  /// Ask before indexing more than this many pages / books in one go.
  static const askAbovePages = 3000;
  static const askAboveBooks = 25;

  /// Books longer than this are not indexed (searching them would mean
  /// holding a very large text in memory).
  static const maxPagesPerBook = 5000;

  /// Results kept per book and in total; further matches are only counted
  /// per book, and the search stops when the total is reached.
  static const maxHitsPerBook = 200;
  static const maxHitsTotal = 5000;

  static const minQueryLength = 2;

  /// Guess for books whose page count is not known yet.
  static const _guessPages = 300;

  // ---- State -------------------------------------------------------------
  String query = '';
  final results = <BookHits>[];
  bool running = false;
  bool truncated = false;
  int totalHits = 0;
  int booksSearched = 0;
  int booksTotal = 0;

  /// Book being indexed right now, and how far along it is.
  Book? indexing;
  int indexingPage = 0;
  int indexingPages = 0;

  /// Books that could not be searched, with the reason.
  final skipped = <Book, String>{};

  int _gen = 0;
  Map<String, int> _order = const {};

  Directory get _dir => Directory(p.join(appDataDir.path, 'search_index'));
  String _key(Book b) => b.fingerprint.isNotEmpty ? b.fingerprint : b.id;
  File _indexFile(Book b) => File(p.join(_dir.path, '${_key(b)}.v1.gz'));

  bool isIndexed(Book b) => _indexFile(b).existsSync();

  SearchPlan plan(List<Book> books) {
    final ready = <Book>[], toIndex = <Book>[], unavailable = <Book>[];
    var pages = 0;
    for (final b in books) {
      if (isIndexed(b)) {
        ready.add(b);
      } else if (b.missing || !File(b.path).existsSync()) {
        unavailable.add(b);
      } else {
        toIndex.add(b);
        pages += b.pageCount > 0 ? b.pageCount : _guessPages;
      }
    }
    return SearchPlan(ready, toIndex, unavailable, pages);
  }

  static String normalizeQuery(String q) => q.trim().replaceAll(RegExp(r'\s+'), ' ');

  void cancel() {
    _gen++;
    if (running) {
      running = false;
      indexing = null;
      notifyListeners();
    }
  }

  void clear() {
    cancel();
    query = '';
    results.clear();
    skipped.clear();
    truncated = false;
    totalHits = 0;
    booksSearched = booksTotal = 0;
    notifyListeners();
  }

  /// Searches [plan]'s books for [q]: indexed ones first (fast), then, when
  /// [indexNew] is set, the others, indexing each on the way.
  Future<void> run(String q, SearchPlan plan, {required bool indexNew}) async {
    final gen = ++_gen;
    query = normalizeQuery(q);
    results.clear();
    skipped.clear();
    truncated = false;
    totalHits = 0;
    booksSearched = 0;
    indexing = null;
    final all = [...plan.ready, ...plan.toIndex, ...plan.unavailable];
    _order = {for (final (i, b) in library.sorted(all).indexed) b.id: i};
    for (final b in plan.unavailable) {
      skipped[b] = 'File not found';
    }
    if (!indexNew) {
      for (final b in plan.toIndex) {
        skipped[b] = 'Not indexed yet';
      }
    }
    final queue = [...plan.ready, if (indexNew) ...plan.toIndex];
    booksTotal = queue.length;
    if (query.length < minQueryLength) {
      running = false;
      notifyListeners();
      return;
    }
    running = true;
    notifyListeners();

    final needle = query.toLowerCase();
    for (final book in queue) {
      if (gen != _gen) return;
      if (!isIndexed(book)) {
        final why = await _index(book, gen);
        if (gen != _gen) return;
        indexing = null;
        if (why != null) {
          skipped[book] = why;
          booksSearched++;
          notifyListeners();
          continue;
        }
      }
      final file = _indexFile(book).path;
      final room = math.min(maxHitsPerBook, maxHitsTotal - totalHits);
      ({int count, List<LibraryHit> hits})? found;
      try {
        found = await Isolate.run(() => _searchIndex(file, needle, room));
      } catch (_) {
        // A damaged index: drop it so the book is indexed again next time.
        try {
          File(file).deleteSync();
        } catch (_) {}
        skipped[book] = 'Index was damaged; search again';
      }
      if (gen != _gen) return;
      booksSearched++;
      if (found != null && found.count > 0) {
        _insert(BookHits(book, found.count, found.hits));
        totalHits += found.hits.length;
        if (totalHits >= maxHitsTotal) {
          truncated = true;
          break;
        }
      }
      notifyListeners();
    }
    if (gen != _gen) return;
    running = false;
    indexing = null;
    notifyListeners();
  }

  void _insert(BookHits r) {
    final k = _order[r.book.id] ?? 1 << 30;
    var i = results.indexWhere((e) => (_order[e.book.id] ?? 1 << 30) > k);
    if (i < 0) i = results.length;
    results.insert(i, r);
  }

  /// Foreground indexing of [book] for the search that is running.
  Future<String?> _index(Book book, int gen) async {
    indexing = book;
    indexingPage = 0;
    indexingPages = book.pageCount;
    notifyListeners();
    var lastNotify = DateTime.now();
    return _extract(
      book,
      cancelled: () => gen != _gen,
      progress: (done, total) {
        indexingPage = done;
        indexingPages = total;
        if (DateTime.now().difference(lastNotify).inMilliseconds > 120) {
          lastNotify = DateTime.now();
          notifyListeners();
        }
      },
    );
  }

  /// Extracts and stores the text of [book]. Returns why it failed, or null.
  Future<String?> _extract(
    Book book, {
    required bool Function() cancelled,
    void Function(int done, int total)? progress,
  }) async {
    PdfDocument? doc;
    try {
      try {
        doc = await PdfDocument.openFile(book.path);
      } catch (_) {
        return 'Could not open (password protected?)';
      }
      final n = doc.pages.length;
      if (n > maxPagesPerBook) return 'Too long to index ($n pages)';
      if (book.pageCount == 0 && n > 0) {
        book.pageCount = n;
        library.changed();
      }
      progress?.call(0, n);
      final nativeDoc = await doc.useNativeDocumentHandle((h) => h).catchError((_) => 0);
      final pages = <String>[];
      const batch = 8;
      for (var i = 0; i < n; i += batch) {
        if (cancelled()) return 'Cancelled';
        final texts = await loadPagesText(doc, nativeDoc, i, math.min(n, i + batch));
        pages.addAll(texts.map(_cleanPage));
        progress?.call(pages.length, n);
      }
      if (cancelled()) return 'Cancelled';
      final file = _indexFile(book).path;
      final text = pages.join(_pageBreak);
      await _dir.create(recursive: true);
      final tmpName = '$file.${newId()}.tmp';
      await Isolate.run(() {
        final tmp = File(tmpName)..writeAsBytesSync(gzip.encode(utf8.encode(text)), flush: true);
        if (File(file).existsSync()) {
          tmp.deleteSync(); // indexed meanwhile by the other job
        } else {
          tmp.renameSync(file);
        }
      });
      return null;
    } catch (e) {
      return 'Could not read the text';
    } finally {
      await doc?.dispose();
    }
  }

  // ---- Background preparation ------------------------------------------------

  /// With [SettingsStore.prepareSearch] on, books are read for search in the
  /// background while the app is open, one at a time, so searches are
  /// instant. Gives way to a search the user starts.
  Book? preparing;

  /// Books still to prepare (while [preparing] is set).
  int preparingLeft = 0;

  bool _bgActive = false;
  int _bgGen = 0;
  Timer? _bgTimer;

  /// Books that failed to index in the background (not retried until restart).
  final _bgFailed = <String>{};

  /// Starts watching the library for books to prepare.
  void attach() {
    library.addListener(() {
      if (!_bgActive) scheduleBackground();
    });
    scheduleBackground(delay: const Duration(seconds: 8));
  }

  void scheduleBackground({Duration delay = const Duration(seconds: 4)}) {
    // A pending start is kept (the library changes often while reading).
    if (!settings.prepareSearch || _bgActive || (_bgTimer?.isActive ?? false)) return;
    _bgTimer = Timer(delay, _runBackground);
  }

  void stopBackground() {
    _bgGen++;
    _bgTimer?.cancel();
  }

  List<Book> _toPrepare() => [
    for (final b in library.books)
      if (!b.missing &&
          !_bgFailed.contains(_key(b)) &&
          b.pageCount <= maxPagesPerBook &&
          !isIndexed(b) &&
          File(b.path).existsSync())
        b,
  ];

  Future<void> _runBackground() async {
    if (_bgActive || !settings.prepareSearch) return;
    _bgActive = true;
    final gen = ++_bgGen;
    bool stop() => gen != _bgGen || !settings.prepareSearch;
    try {
      while (!stop()) {
        if (running) {
          // The user's own search reads books itself; wait for it.
          await Future.delayed(const Duration(seconds: 2));
          continue;
        }
        final todo = _toPrepare();
        if (todo.isEmpty) break;
        final book = todo.first;
        preparing = book;
        preparingLeft = todo.length;
        notifyListeners();
        final why = await _extract(book, cancelled: () => stop() || running);
        if (why != null && why != 'Cancelled') _bgFailed.add(_key(book));
        // Leave PDFium free for the reader now and then.
        await Future.delayed(const Duration(milliseconds: 250));
      }
    } finally {
      _bgActive = false;
      preparing = null;
      preparingLeft = 0;
      notifyListeners();
    }
  }

  /// Control characters (line breaks, PDFium's markers) and runs of
  /// whitespace become one space, so phrases match across line breaks.
  static String _cleanPage(String t) => t.replaceAll(RegExp(r'[\s\x00-\x1f￾￿]+'), ' ').trim();

  // ---- Index maintenance ---------------------------------------------------

  /// Size of the stored index in bytes.
  Future<int> indexSize() async {
    var total = 0;
    if (!await _dir.exists()) return 0;
    await for (final f in _dir.list()) {
      if (f is File) total += await f.length();
    }
    return total;
  }

  Future<void> clearIndex() async {
    cancel();
    stopBackground();
    if (await _dir.exists()) await _dir.delete(recursive: true);
    notifyListeners();
  }

  /// Deletes the indexes of books no longer in the library.
  Future<void> prune() async {
    if (!await _dir.exists()) return;
    final keep = {for (final b in library.books) '${_key(b)}.v1.gz'};
    await for (final f in _dir.list()) {
      if (f is File && !keep.contains(p.basename(f.path))) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }
}

/// Runs on a background isolate: finds [needle] (lower case) in a stored index.
({int count, List<LibraryHit> hits}) _searchIndex(String path, String needle, int maxHits) {
  final text = utf8.decode(gzip.decode(File(path).readAsBytesSync()));
  final pages = text.split('\f');
  final hits = <LibraryHit>[];
  var count = 0;
  for (var pi = 0; pi < pages.length; pi++) {
    final page = pages[pi];
    final lower = page.toLowerCase();
    var nth = 0;
    var at = lower.indexOf(needle);
    while (at >= 0) {
      count++;
      if (hits.length < maxHits) {
        final s = _wordStart(page, math.max(0, at - 50), at);
        final e = math.min(page.length, at + needle.length + 70);
        final start = math.min(at, page.length);
        hits.add(
          LibraryHit(pi, nth, page.substring(math.min(s, start), math.max(e, start)), start - math.min(s, start), needle.length),
        );
      }
      nth++;
      at = lower.indexOf(needle, at + needle.length);
    }
  }
  return (count: count, hits: hits);
}

/// Moves [s] forward to the start of a word, unless that passes [limit].
int _wordStart(String text, int s, int limit) {
  if (s == 0) return 0;
  final sp = text.indexOf(' ', s);
  return sp >= 0 && sp + 1 < limit ? sp + 1 : s;
}

final librarySearch = LibrarySearch();

/// Separates pages in a stored index (never left inside page text).
const _pageBreak = '\f';
