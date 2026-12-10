import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../library_store.dart';
import '../models.dart';
import '../pdf/cutouts.dart';
import '../pdf/image_regions.dart';
import '../pdf/page_render.dart';
import '../settings.dart';
import '../thumbnails.dart';
import 'text_selection.dart';

/// A position in the document: page index + fraction of the page scrolled.
enum FitMode { width, page, custom }

class ViewPos {
  const ViewPos(this.page, [this.frac = 0]);
  final int page;
  final double frac;
}

class SearchHit {
  SearchHit(this.page, this.rects, this.snippet, this.matchStart, this.matchLength);
  final int page;

  /// Normalized (0..1) page rectangles.
  final List<Rect> rects;
  final String snippet;
  final int matchStart;
  final int matchLength;
}

class OutlineEntry {
  OutlineEntry(this.node, this.depth, this.page);
  final PdfOutlineNode node;
  final int depth;
  final int page; // 0-based, -1 if unknown
}

/// Global hook used to ask for a PDF password (wired up in main.dart).
Future<String?> Function(String title)? askPdfPassword;

class ReaderController extends ChangeNotifier {
  ReaderController(this.book) {
    settings.addListener(_onSettings);
    _lastAutoCrop = settings.autoCrop;
    _lastSpread = (settings.twoPages, settings.coverAlone);
    vScroll.addListener(_onScroll);
  }

  final Book book;
  PdfDocument? doc;
  Object? error;
  bool get loading => doc == null && error == null;
  int _nativeDoc = 0;

  List<PdfOutlineNode> outline = const [];
  List<OutlineEntry> flatOutline = const [];

  // ---- Layout -------------------------------------------------------------
  final vScroll = ScrollController();
  final hScroll = ScrollController();
  Size viewport = Size.zero;
  double zoom = 1;

  /// How the zoom is chosen: fit the page width, fit the whole page on
  /// screen, or a custom zoom from pinching / Ctrl+wheel.
  FitMode fit = settings.fitPage ? FitMode.page : FitMode.width;
  static const gap = 10.0;
  static const minZoom = 0.4, maxZoom = 6.0;

  // Pages are laid out in rows of one or two. Sizes are as shown, so with
  // width and height swapped when the pages are turned sideways.
  List<List<int>> _rows = const [];
  List<int> _rowOf = const [];
  List<double> _rowOffsets = const [];
  List<double> _rowHeights = const [];
  List<double> _heights = const [];
  List<double> _widths = const [];
  double pageWidth = 0;
  double contentWidth = 0;
  bool _initialJumpDone = false;

  int currentPage = 0;
  int get pageCount => doc?.pages.length ?? 0;

  final _crops = <int, Rect>{};
  final _regions = <int, Future<List<Rect>>>{};
  final _imageText = <int, Future<List<Rect>>>{};
  final _art = <int, Future<PageArt>>{};
  final _links = <int, Future<List<PdfLink>>>{};
  final _texts = <int, Future<PdfPageText>>{};

  // ---- History ------------------------------------------------------------
  final backStack = <ViewPos>[];
  final forwardStack = <ViewPos>[];

  // ---- Search -------------------------------------------------------------
  String query = '';
  final hits = <SearchHit>[];
  final hitsByPage = <int, List<int>>{};
  int hitIndex = -1;
  bool searching = false;
  int searchedPages = 0;
  int _searchGen = 0;

  bool _disposed = false;

  final _fileChecked = Completer<void>();

  /// Done once the library entry matches the file this reader shows (it may
  /// have been changed since the book was last open).
  Future<void> get fileChecked => _fileChecked.future;

  Future<void> open() async {
    if (_disposed) return;
    try {
      await library.refreshFingerprint(book);
    } finally {
      _fileChecked.complete();
    }
    if (_disposed) return;
    try {
      final d = await PdfDocument.openFile(book.path, passwordProvider: () => askPdfPassword?.call(book.displayTitle));
      if (_disposed) {
        await d.dispose();
        return;
      }
      _nativeDoc = await d.useNativeDocumentHandle((h) => h).catchError((_) => 0);
      if (_disposed) {
        await d.dispose();
        return;
      }
      doc = d;
      book
        ..pageCount = d.pages.length
        ..lastOpened = DateTime.now()
        ..lastPage = book.lastPage.clamp(0, math.max(0, d.pages.length - 1));
      currentPage = book.lastPage;
      library.changed();
      unawaited(thumbnails.ensureFromDocument(book, d));
      _relayout();
      // If the view was laid out before the document finished loading,
      // restore the reading position now.
      if (!viewport.isEmpty && !_initialJumpDone) {
        _initialJumpDone = true;
        _jumpAfterLayout(ViewPos(book.lastPage, book.pageOffset));
      }
      notifyListeners();
      _loadOutline();
      if (settings.autoCrop) _startCropJob();
    } catch (e) {
      if (_disposed) return;
      error = e;
      notifyListeners();
    }
  }

  Future<void> _loadOutline() async {
    try {
      outline = await doc!.loadOutline();
      final flat = <OutlineEntry>[];
      void walk(List<PdfOutlineNode> nodes, int depth) {
        for (final n in nodes) {
          flat.add(OutlineEntry(n, depth, (n.dest?.pageNumber ?? 0) - 1));
          walk(n.children, depth + 1);
        }
      }

      walk(outline, 0);
      flatOutline = flat;
      if (!_disposed) notifyListeners();
    } catch (_) {}
  }

  /// Index into [flatOutline] of the chapter containing [page].
  int chapterIndexFor(int page) {
    var best = -1;
    for (var i = 0; i < flatOutline.length; i++) {
      final p = flatOutline[i].page;
      if (p >= 0 && p <= page && (best < 0 || p >= flatOutline[best].page)) best = i;
    }
    return best;
  }

  // ---- Layout ---------------------------------------------------------------

  Rect cropFor(int page) => settings.autoCrop ? (_crops[page] ?? fullPage) : fullPage;

  double pageWidthOf(int i) => i < _widths.length ? _widths[i] : pageWidth;
  double pageHeight(int i) => _heights.isEmpty ? 0 : _heights[i];

  /// Quarter turns clockwise the pages are shown at.
  int get rotation => book.rotation;
  bool get _sideways => rotation.isOdd;

  /// Two pages next to each other (pointless for a one-page document).
  bool get twoUp => settings.twoPages && pageCount > 1;

  int get rowCount => _rows.length;
  List<int> pagesInRow(int row) => _rows[row];
  double rowExtent(int row) => _rowHeights[row] + gap;

  /// The pages shown next to each other with [page] (itself included).
  List<int> spreadOf(int page) => page >= 0 && page < _rowOf.length ? _rows[_rowOf[page]] : [page];

  /// "12", or "12–13" when two pages are shown.
  String pageLabel(int page) {
    final s = spreadOf(page);
    return s.length == 1 ? '${s.first + 1}' : '${s.first + 1}–${s.last + 1}';
  }

  bool _isRightPage(int i) => twoUp && (settings.coverAlone ? i.isEven : i.isOdd);

  /// Left edge of page [i] in the content. Two pages meet in the middle.
  double pageLeft(int i) {
    if (!twoUp) return (contentWidth - pageWidthOf(i)) / 2;
    return _isRightPage(i) ? (contentWidth + gap) / 2 : (contentWidth - gap) / 2 - pageWidthOf(i);
  }

  double get _margin => viewport.width >= 700 ? 24.0 : 4.0;

  /// Width of a page at zoom 1 (fit width).
  double get _baseWidth {
    final w = viewport.width - 2 * _margin;
    return math.min(twoUp ? (w - gap) / 2 : w, 1100.0);
  }

  /// Height / width of page [i] as shown (cropped and turned).
  double _aspect(int i) {
    final p = doc!.pages[i];
    final c = cropFor(i);
    final a = (c.height * p.height) / (c.width * p.width);
    return _sideways ? 1 / a : a;
  }

  /// Turns a point of the cropped page (0..1) into one of the page as shown.
  Offset _toShown(Offset n) => switch (rotation) {
    1 => Offset(1 - n.dy, n.dx),
    2 => Offset(1 - n.dx, 1 - n.dy),
    3 => Offset(n.dy, 1 - n.dx),
    _ => n,
  };

  Offset _fromShown(Offset v) => switch (rotation) {
    1 => Offset(v.dy, 1 - v.dx),
    2 => Offset(1 - v.dx, 1 - v.dy),
    3 => Offset(1 - v.dy, v.dx),
    _ => v,
  };

  /// Zoom at which page [i] fits entirely on screen (never wider than fit-width).
  double _fitPageZoom(int i) {
    final d = doc;
    if (d == null || viewport.isEmpty || d.pages.isEmpty) return 1;
    final aspect = _aspect(i.clamp(0, d.pages.length - 1));
    final z = (viewport.height - 2 * gap) / aspect / _baseWidth;
    // May go below minZoom: a tall page on a phone held sideways.
    return z.clamp(0.1, 1.0);
  }

  void _relayout() {
    final d = doc;
    if (d == null || viewport.isEmpty) return;
    if (fit == FitMode.page) zoom = _fitPageZoom(currentPage);
    if (fit == FitMode.width) zoom = 1;
    final margin = _margin;
    final base = _baseWidth;
    pageWidth = math.max(80, base * zoom);
    final n = d.pages.length;
    final heights = List<double>.filled(n, 0);
    final widths = List<double>.filled(n, pageWidth);
    var maxW = fit == FitMode.page ? 0.0 : pageWidth;
    for (var i = 0; i < n; i++) {
      // Fit-page: every page gets the size that makes *it* fit the screen
      // (pages can differ in shape, especially after margin cropping).
      if (fit == FitMode.page) widths[i] = math.max(80, base * _fitPageZoom(i));
      maxW = math.max(maxW, widths[i]);
      heights[i] = widths[i] * _aspect(i);
    }
    final rows = <List<int>>[];
    final rowOf = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      if (i > 0 && _isRightPage(i)) {
        rows.last.add(i);
      } else {
        rows.add([i]);
      }
      rowOf[i] = rows.length - 1;
    }
    final rowHeights = [for (final r in rows) r.map((i) => heights[i]).reduce(math.max)];
    final rowOffsets = List<double>.filled(rows.length, 0);
    var y = gap;
    for (var r = 0; r < rows.length; r++) {
      rowOffsets[r] = y;
      y += rowHeights[r] + gap;
    }
    contentWidth = math.max(viewport.width, (twoUp ? 2 * maxW + gap : maxW) + 2 * margin);
    _widths = widths;
    _heights = heights;
    _rows = rows;
    _rowOf = rowOf;
    _rowHeights = rowHeights;
    _rowOffsets = rowOffsets;
  }

  /// Called by the view on every layout.
  void setViewport(Size size) {
    if (size == viewport) return;
    final pos = _initialJumpDone ? currentPos() : null;
    viewport = size;
    _relayout();
    if (!_initialJumpDone && doc != null) {
      _initialJumpDone = true;
      _jumpAfterLayout(ViewPos(book.lastPage, book.pageOffset));
    } else if (pos != null) {
      _jumpAfterLayout(pos);
    }
  }

  /// Index of the page at content offset [y] (a page owns the gap below it);
  /// of two pages side by side the first, or the one at [x] if given.
  int pageAt(double y, [double? x]) {
    if (_rows.isEmpty) return 0;
    final row = _rows[_rowAt(y)];
    return x != null && x > contentWidth / 2 ? row.last : row.first;
  }

  double _topOf(int page) => _rowOffsets[_rowOf[page]];

  int _rowAt(double y) {
    var lo = 0, hi = _rowOffsets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_rowOffsets[mid] <= y) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  ViewPos currentPos() {
    // A jump is queued for the next frame: that is where we really are.
    if (_pendingJump != null) return _pendingJump!;
    if (!vScroll.hasClients || _rows.isEmpty) return ViewPos(currentPage);
    final top = vScroll.offset;
    final i = pageAt(top + gap);
    // Can pass 1 when the page next to it is taller.
    final most = math.max(1.0, _rowHeights[_rowOf[i]] / math.max(1, _heights[i]));
    final frac = ((top - _topOf(i)) / math.max(1, _heights[i])).clamp(0.0, most);
    return ViewPos(i, frac);
  }

  double _offsetFor(ViewPos pos) {
    if (_rows.isEmpty) return 0;
    final i = pos.page.clamp(0, _heights.length - 1);
    return _topOf(i) + pos.frac * _heights[i] - (pos.frac == 0 ? gap / 2 : 0);
  }

  ViewPos? _pendingJump;

  void _jumpAfterLayout(ViewPos pos, {double? hOffset, bool immediate = false}) {
    // For a re-layout of a document already on screen, move now so the frame
    // being built already shows the right place (no flash of other pages);
    // the jump below re-applies it once the new sizes are known.
    if (immediate && _rows.isNotEmpty) {
      _correctScroll(vScroll, _offsetFor(pos));
      if (hOffset != null) _correctScroll(hScroll, hOffset);
    }
    final first = _pendingJump == null;
    _pendingJump = pos;
    if (!first) return; // the queued callback will use the latest position
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      final pos = _pendingJump;
      _pendingJump = null;
      if (pos == null) return; // superseded by a direct jump
      if (vScroll.hasClients) {
        final max = vScroll.position.maxScrollExtent;
        vScroll.jumpTo(_offsetFor(pos).clamp(0.0, max));
      }
      if (hOffset != null && hScroll.hasClients) {
        hScroll.jumpTo(hOffset.clamp(0.0, hScroll.position.maxScrollExtent));
      }
      _onScroll();
    });
  }

  /// Sets a scroll position without a frame in between (the next layout
  /// uses it), so re-layouts don't flash the wrong part of the document.
  void _correctScroll(ScrollController s, double v) {
    if (!s.hasClients) return;
    final p = s.position;
    if (p.hasPixels && (p.pixels - v).abs() > 0.5) p.correctPixels(math.max(0.0, v));
  }

  /// Re-layout while keeping the same content at the top of the screen.
  void _relayoutKeeping() {
    final pos = currentPos();
    _relayout();
    _jumpAfterLayout(pos, immediate: true);
    notifyListeners();
  }

  // ---- Zoom -----------------------------------------------------------------

  /// Fitting a page can zoom out further than zooming by hand; from there,
  /// zooming out stays put.
  double get lowestZoom => math.min(minZoom, zoom);

  /// Zooms by [factor] keeping the content under [focal] (viewport coords) fixed.
  void zoomBy(double factor, {Offset? focal}) {
    final newZoom = (zoom * factor).clamp(lowestZoom, maxZoom);
    if ((newZoom - zoom).abs() < 0.001 || _rows.isEmpty) return;
    focal ??= Offset(viewport.width / 2, viewport.height / 2);
    final vOff = vScroll.hasClients ? vScroll.offset : 0.0;
    final hOff = hScroll.hasClients ? hScroll.offset : 0.0;
    final cy = vOff + focal.dy;
    final i = pageAt(cy, hOff + focal.dx);
    final frac = (cy - _topOf(i)) / math.max(1, _heights[i]);
    final relX = (hOff + focal.dx - pageLeft(i)) / pageWidthOf(i);

    zoom = newZoom;
    fit = FitMode.custom;
    _relayout();

    final newCy = _topOf(i) + frac * _heights[i];
    final newH = pageLeft(i) + relX * pageWidthOf(i) - focal.dx;
    final targetV = newCy - focal.dy;
    _correctScroll(vScroll, targetV);
    _correctScroll(hScroll, newH);
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      if (vScroll.hasClients) {
        vScroll.jumpTo(targetV.clamp(0.0, vScroll.position.maxScrollExtent));
      }
      if (hScroll.hasClients) {
        hScroll.jumpTo(newH.clamp(0.0, hScroll.position.maxScrollExtent));
      }
    });
  }

  void setZoom(double z) => zoomBy(z / zoom);

  /// Switches between fit-width and fit-page (the choice is remembered).
  void setFit(FitMode mode) {
    final page = currentPage;
    fit = mode;
    if (mode != FitMode.custom) settings.update((s) => s.fitPage = mode == FitMode.page);
    _relayout();
    _jumpAfterLayout(ViewPos(page), immediate: true);
    notifyListeners();
    if (hScroll.hasClients) hScroll.jumpTo(0);
  }

  /// Turns all pages of this book by [quarterTurns] clockwise (remembered).
  void rotate(int quarterTurns) {
    book.rotation = (book.rotation + quarterTurns) % 4;
    library.changed();
    _refit();
  }

  /// After a change in how pages are arranged: fit them to the window again,
  /// staying on the current page.
  void _refit() {
    final page = _pendingJump?.page ?? currentPage;
    if (fit == FitMode.custom) fit = defaultFit;
    _relayout();
    if (_initialJumpDone) _jumpAfterLayout(ViewPos(page), immediate: true, hOffset: 0);
    notifyListeners();
  }

  FitMode get defaultFit => settings.fitPage ? FitMode.page : FitMode.width;

  // ---- Scrolling, progress ----------------------------------------------------

  Timer? _saveTimer;

  void _onScroll() {
    if (!vScroll.hasClients || _rows.isEmpty) return;
    final pos = currentPos();
    // The page a third down the screen, unless the one above it is still
    // whole (several low rows on screen).
    final probe = vScroll.offset + viewport.height * 0.3;
    final page = pos.frac < 0.02 ? pos.page : pageAt(probe);
    _storePos(pos);
    if (page != currentPage) {
      currentPage = page;
      notifyListeners();
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 1200), library.changed);
  }

  void _storePos(ViewPos pos) {
    final spread = spreadOf(pos.page);
    book
      // The last two pages side by side: the book has been read to the end.
      ..lastPage = spread.last == pageCount - 1 ? spread.last : pos.page
      ..pageOffset = pos.frac.clamp(0.0, 1.0);
  }

  // ---- Navigation -----------------------------------------------------------

  void goTo(ViewPos pos, {bool record = true}) {
    if (record) {
      backStack.add(currentPos());
      if (backStack.length > 200) backStack.removeAt(0);
      forwardStack.clear();
    }
    _pendingJump = null;
    if (vScroll.hasClients) {
      vScroll.jumpTo(_offsetFor(pos).clamp(0.0, vScroll.position.maxScrollExtent));
    }
    notifyListeners();
  }

  void goToPage(int page, {bool record = true}) => goTo(ViewPos(page.clamp(0, pageCount - 1)), record: record);

  /// Turns to the next ([direction] 1) or previous (-1) page or pair of pages.
  void turnPage(int direction) {
    if (_rows.isEmpty) return;
    final row = (_rowOf[currentPage] + direction).clamp(0, _rows.length - 1);
    goToPage(_rows[row].first, record: false);
  }

  bool get canGoBack => backStack.isNotEmpty;
  bool get canGoForward => forwardStack.isNotEmpty;

  void goBack() {
    if (backStack.isEmpty) return;
    forwardStack.add(currentPos());
    goTo(backStack.removeLast(), record: false);
  }

  void goForward() {
    if (forwardStack.isEmpty) return;
    backStack.add(currentPos());
    goTo(forwardStack.removeLast(), record: false);
  }

  /// Scrolls by a fraction of the screen (used for page-turn keys and taps).
  /// Left/right keys: while zoomed wider than the window, scroll sideways
  /// ([fraction] of the window width); at the edge, turn the page.
  void sideways(double fraction) {
    if (hScroll.hasClients && contentWidth > viewport.width + 1) {
      final pos = hScroll.position;
      final target = (pos.pixels + viewport.width * fraction).clamp(0.0, pos.maxScrollExtent);
      if ((target - pos.pixels).abs() > 0.5) {
        hScroll.animateTo(target, duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
        return;
      }
    }
    turnPage(fraction > 0 ? 1 : -1);
  }

  void scrollScreen(double fraction) {
    if (!vScroll.hasClients) return;
    // In fit-page mode, page keys and edge taps turn whole pages.
    if (fit == FitMode.page && fraction.abs() >= 0.5) {
      turnPage(fraction > 0 ? 1 : -1);
      return;
    }
    final target = (vScroll.offset + viewport.height * fraction).clamp(0.0, vScroll.position.maxScrollExtent);
    vScroll.animateTo(target, duration: const Duration(milliseconds: 180), curve: Curves.easeOut);
  }

  ViewPos? posForDest(PdfDest? dest) {
    final d = doc;
    if (dest == null || d == null) return null;
    final i = dest.pageNumber - 1;
    if (i < 0 || i >= d.pages.length) return null;
    final page = d.pages[i];
    double? top;
    final params = dest.params;
    if (params != null) {
      if (dest.command == PdfDestCommand.xyz && params.length >= 2) top = params[1];
      if ((dest.command == PdfDestCommand.fitH || dest.command == PdfDestCommand.fitBH) && params.isNotEmpty) {
        top = params[0];
      }
    }
    if (top == null || rotation != 0 || page.rotation != PdfPageRotation.none) return ViewPos(i);
    final yNorm = ((page.height - top) / page.height).clamp(0.0, 1.0);
    final c = cropFor(i);
    final frac = ((yNorm - c.top) / c.height - 0.02).clamp(0.0, 1.0);
    return ViewPos(i, frac);
  }

  void goToDest(PdfDest? dest) {
    final pos = posForDest(dest);
    if (pos != null) goTo(pos);
  }

  // ---- Per-page data ---------------------------------------------------------

  Future<List<PdfLink>> linksFor(int page) => _links.putIfAbsent(page, () async {
    try {
      return await doc!.pages[page].loadLinks(compact: true);
    } catch (_) {
      return const <PdfLink>[];
    }
  });

  Future<PdfPageText> textFor(int page) => _texts.putIfAbsent(page, () => doc!.pages[page].loadStructuredText());

  Future<List<Rect>> imageRegionsFor(int page) => _regions.putIfAbsent(page, () async {
    if (_nativeDoc == 0) return const <Rect>[];
    try {
      return await loadImageRegions(doc!, _nativeDoc, page);
    } catch (_) {
      return const <Rect>[];
    }
  });

  /// The images on [page], split into cut-outs with transparency and plain
  /// rectangular ones.
  Future<PageArt> artFor(int page) => _art.putIfAbsent(page, () async {
    final images = await imageRegionsFor(page);
    if (images.isEmpty) return const PageArt([], null);
    try {
      return await loadPageArt(_nativeDoc, page);
    } catch (_) {
      return PageArt(images, null);
    }
  });

  /// Boxes of the characters that lie on or next to images on [page], so the
  /// renderer can recolor labels beside a picture like normal text.
  Future<List<Rect>> imageTextFor(int page, List<Rect> images) => _imageText.putIfAbsent(page, () async {
    if (images.isEmpty) return const <Rect>[];
    try {
      return textNearImages(await textFor(page), doc!.pages[page], images);
    } catch (_) {
      return const <Rect>[];
    }
  });

  /// Normalized rect of a [PdfRect] on [page].
  Rect normRect(int page, PdfRect r) {
    final p = doc!.pages[page];
    final rr = r.toRect(page: p);
    return Rect.fromLTRB(rr.left / p.width, rr.top / p.height, rr.right / p.width, rr.bottom / p.height);
  }

  // ---- Text selection --------------------------------------------------------

  late final selection = MouseTextSelection((page) async => textFor(page));

  /// The spot on a page under [local] (viewport coords).
  PagePoint? pagePointAt(Offset local) {
    final d = doc;
    if (d == null || _rows.isEmpty || !vScroll.hasClients) return null;
    final y = vScroll.offset + local.dy;
    final x = (hScroll.hasClients ? hScroll.offset : 0.0) + local.dx;
    final i = pageAt(y, x);
    final crop = cropFor(i);
    final page = d.pages[i];
    final n = _fromShown(Offset((x - pageLeft(i)) / pageWidthOf(i), (y - _topOf(i)) / math.max(1, _heights[i])));
    final nx = crop.left + n.dx * crop.width;
    final ny = crop.top + n.dy * crop.height;
    return (page: i, point: Offset(nx * page.width, ny * page.height).toPdfPoint(page: page));
  }

  Future<void> copySelection() async {
    final text = await selection.text();
    if (text.isNotEmpty) await Clipboard.setData(ClipboardData(text: text));
  }

  // ---- Rendering -----------------------------------------------------------

  /// Last rendered bitmap of recently shown pages. A page that is rebuilt
  /// (after zooming or scrolling back) shows this, scaled, until its new
  /// render is ready, instead of flashing blank.
  final _previews = <int, ui.Image>{};
  static const _previewBudget = 40e6; // pixels (~160 MB)

  ui.Image? previewFor(int page) => _previews[page]?.clone();

  void rememberRender(int page, ui.Image image) {
    _previews.remove(page)?.dispose();
    _previews[page] = image.clone(); // most recent last
    var total = 0.0;
    for (final im in _previews.values) {
      total += im.width * im.height;
    }
    while (total > _previewBudget && _previews.length > 1) {
      final oldest = _previews.keys.first;
      final im = _previews.remove(oldest)!;
      total -= im.width * im.height;
      im.dispose();
    }
  }

  int _activeRenders = 0;
  final _waiting = <Completer<void>>[];

  /// Renders a page for display. [alive] is polled so work for pages that
  /// scrolled away is skipped.
  Future<ui.Image?> renderForDisplay(int index, int widthPx, bool Function() alive) async {
    final d = doc;
    if (d == null) return null;
    // Limit concurrency; newest requests (currently visible pages) go first.
    if (_activeRenders >= 2) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    _activeRenders++;
    try {
      if (!alive() || _disposed) return null;
      final colors = settings.pageColors;
      var images = const <Rect>[];
      var text = const <Rect>[];
      PageCutouts? cutouts;
      if (colors != null && settings.keepImageColors) {
        final art = await artFor(index);
        images = art.plain;
        cutouts = art.cutouts;
        text = await imageTextFor(index, images);
      }
      if (!alive()) return null;
      return await renderPage(
        d.pages[index],
        widthPx: widthPx,
        crop: cropFor(index),
        colors: colors,
        images: images,
        text: text,
        cutouts: cutouts,
      );
    } catch (_) {
      return null;
    } finally {
      _activeRenders--;
      if (_waiting.isNotEmpty) _waiting.removeLast().complete();
    }
  }

  // ---- Auto crop -------------------------------------------------------------

  bool _lastAutoCrop = false;
  (bool, bool) _lastSpread = (false, false);
  int _cropGen = 0;

  void _onSettings() {
    final spread = (settings.twoPages, settings.coverAlone);
    if (spread != _lastSpread) {
      _lastSpread = spread;
      _refit();
    }
    if (settings.autoCrop != _lastAutoCrop) {
      _lastAutoCrop = settings.autoCrop;
      if (settings.autoCrop) {
        _startCropJob();
      } else {
        _cropGen++;
      }
      _relayoutKeeping();
    } else {
      notifyListeners();
    }
  }

  Future<void> _startCropJob() async {
    final d = doc;
    if (d == null) return;
    final gen = ++_cropGen;
    final n = d.pages.length;
    // Start at the current page and spread outwards.
    final order = <int>[];
    for (var k = 0; order.length < n; k++) {
      if (currentPage + k < n) order.add(currentPage + k);
      if (k > 0 && currentPage - k >= 0) order.add(currentPage - k);
    }
    var pending = 0;
    var lastApply = DateTime.now();
    for (final i in order) {
      if (gen != _cropGen || _disposed) return;
      if (_crops.containsKey(i)) continue;
      try {
        var r = await detectContentBounds(d.pages[i]);
        // Never crop into an image (illustrations often have light edges).
        for (final img in await imageRegionsFor(i)) {
          r = r.expandToInclude(img.intersect(fullPage));
        }
        _crops[i] = r;
      } catch (_) {
        _crops[i] = fullPage;
      }
      pending++;
      final now = DateTime.now();
      if (pending >= 6 || now.difference(lastApply).inMilliseconds > 400) {
        pending = 0;
        lastApply = now;
        if (gen == _cropGen && !_disposed) _relayoutKeeping();
      }
    }
    if (pending > 0 && gen == _cropGen && !_disposed) _relayoutKeeping();
  }

  // ---- Bookmarks ---------------------------------------------------------------

  Bookmark? bookmarkOn(int page) => book.bookmarks.where((b) => b.page == page).firstOrNull;

  /// Bookmark on the current page, or on the page shown next to it.
  Bookmark? get currentBookmark => spreadOf(currentPage).map(bookmarkOn).nonNulls.firstOrNull;

  void toggleBookmark() {
    final existing = currentBookmark;
    if (existing != null) {
      book.bookmarks.remove(existing);
    } else {
      final ch = chapterIndexFor(currentPage);
      final pos = currentPos();
      book.bookmarks.add(
        Bookmark(
          id: newId(),
          page: currentPage,
          label: ch >= 0 ? flatOutline[ch].node.title.trim() : 'Page ${currentPage + 1}',
          offset: pos.page == currentPage ? pos.frac.clamp(0.0, 1.0) : 0,
          created: DateTime.now(),
        ),
      );
      book.bookmarks.sort((a, b) => a.page.compareTo(b.page));
    }
    library.changed();
    notifyListeners();
  }

  // ---- Search ------------------------------------------------------------------

  Future<void> search(String q) async {
    q = q.trim();
    final gen = ++_searchGen;
    query = q;
    hits.clear();
    hitsByPage.clear();
    hitIndex = -1;
    searchedPages = 0;
    if (q.isEmpty || doc == null) {
      searching = false;
      notifyListeners();
      return;
    }
    searching = true;
    notifyListeners();
    final n = pageCount;
    final start = currentPage;
    var lastNotify = DateTime.now();
    for (var i = 0; i < n; i++) {
      if (gen != _searchGen || _disposed) return;
      PdfPageText text;
      try {
        text = await textFor(i);
      } catch (_) {
        continue;
      }
      await for (final m in text.allMatches(q)) {
        final rects = <Rect>[for (final f in m.enumerateFragmentBoundingRects()) normRect(i, f.bounds)];
        final s = math.max(0, m.start - 40);
        final e = math.min(text.fullText.length, m.end + 60);
        final snippet = text.fullText.substring(s, e).replaceAll(RegExp(r'\s+'), ' ');
        final pre = text.fullText.substring(s, m.start).replaceAll(RegExp(r'\s+'), ' ').length;
        hitsByPage.putIfAbsent(i, () => []).add(hits.length);
        hits.add(SearchHit(i, rects, snippet, pre, m.end - m.start));
        // Select the first hit at or after the reading position.
        if (hitIndex < 0 && i >= start) {
          hitIndex = hits.length - 1;
        }
      }
      searchedPages = i + 1;
      final now = DateTime.now();
      if (now.difference(lastNotify).inMilliseconds > 150) {
        lastNotify = now;
        notifyListeners();
      }
    }
    if (gen != _searchGen) return;
    if (hitIndex < 0 && hits.isNotEmpty) hitIndex = 0;
    searching = false;
    notifyListeners();
  }

  void clearSearch() => search('');

  /// Opens a result of the library-wide search: searches this document for
  /// [q] and shows occurrence [nth] on [page] (or the page itself if the
  /// reader's text finds it differently).
  Future<void> showSearchResult(String q, int page, int nth, {bool record = true}) async {
    // Wait for the document and the first layout (a freshly opened tab).
    for (var i = 0; i < 300; i++) {
      if (_disposed || error != null) return;
      if (doc != null && _initialJumpDone && _pendingJump == null && vScroll.hasClients) break;
      await Future.delayed(const Duration(milliseconds: 16));
    }
    if (_disposed || doc == null) return;
    page = page.clamp(0, pageCount - 1);
    // Go to the page right away; the exact spot follows once found.
    if (currentPage != page) goToPage(page, record: record);
    record = false;
    if (q.trim() != query) {
      // ignore: unawaited_futures
      search(q);
    }
    final gen = _searchGen;
    // Wait until the search has passed the page.
    while (!_disposed && gen == _searchGen && searching && searchedPages <= page) {
      await Future.delayed(const Duration(milliseconds: 30));
    }
    if (_disposed || gen != _searchGen) return;
    final onPage = hitsByPage[page];
    if (onPage != null && onPage.isNotEmpty) {
      showHit(onPage[nth.clamp(0, onPage.length - 1)], record: record);
    } else {
      goToPage(page, record: record);
    }
  }

  void showHit(int index, {bool record = false}) {
    if (index < 0 || index >= hits.length) return;
    hitIndex = index;
    final h = hits[index];
    final c = cropFor(h.page);
    // The hit's box on the page as shown (cropped and turned), 0..1.
    Rect shown(Rect r) => Rect.fromPoints(
      _toShown(Offset((r.left - c.left) / c.width, (r.top - c.top) / c.height)),
      _toShown(Offset((r.right - c.left) / c.width, (r.bottom - c.top) / c.height)),
    );
    final top = h.rects.isEmpty ? 0.0 : h.rects.map((r) => shown(r).top).reduce(math.min);
    final y = top.clamp(0.0, 1.0);
    // Put the hit about a third down the screen.
    final frac = (y - viewport.height * 0.3 / math.max(1, pageHeight(h.page))).clamp(0.0, 1.0);
    goTo(ViewPos(h.page, frac), record: record);
    if (hScroll.hasClients && h.rects.isNotEmpty && contentWidth > viewport.width) {
      final x = pageLeft(h.page) + shown(h.rects.first).left * pageWidthOf(h.page);
      hScroll.jumpTo((x - viewport.width * 0.3).clamp(0.0, hScroll.position.maxScrollExtent));
    }
  }

  void nextHit() => hits.isEmpty ? null : showHit((hitIndex + 1) % hits.length);
  void prevHit() => hits.isEmpty ? null : showHit((hitIndex - 1 + hits.length) % hits.length);

  void refresh() => notifyListeners();

  /// Writes the current reading position into the library entry.
  void saveProgress() {
    if (doc == null || _rows.isEmpty || !vScroll.hasClients) return;
    _storePos(currentPos());
    library.changed();
  }

  // ---- Lifecycle -------------------------------------------------------------

  /// After [close]: done when the PDF file is no longer in use.
  Future<void> released = Future.value();

  Future<void> close() async {
    _saveTimer?.cancel();
    saveProgress();
    library.changed();
    dispose();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final im in _previews.values) {
      im.dispose();
    }
    _previews.clear();
    selection.dispose();
    _searchGen++;
    _cropGen++;
    settings.removeListener(_onSettings);
    vScroll.dispose();
    hScroll.dispose();
    for (final c in _waiting) {
      c.complete();
    }
    final d = doc;
    doc = null;
    // Give in-flight renders a moment to finish before freeing the document.
    released = Future.delayed(const Duration(milliseconds: 500), () => d?.dispose());
    super.dispose();
  }
}
