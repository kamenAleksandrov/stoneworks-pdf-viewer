import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

/// A place on a page (0-based), in PDF page coordinates.
typedef PagePoint = ({int page, PdfPoint point});

/// A position between two characters of a page's text.
typedef TextCaret = ({int page, int index});

/// Text selected with the mouse; it can span pages.
///
/// The ends are stored as points and turned into text positions once the
/// page's text has loaded, so a quick drag on a fresh page isn't lost.
class MouseTextSelection extends ChangeNotifier {
  MouseTextSelection(this._load);

  final Future<PdfPageText> Function(int page) _load;
  final _texts = <int, PdfPageText>{};
  final _loading = <int>{};
  bool _disposed = false;

  PagePoint? _anchorAt, _focusAt;
  TextCaret? _anchor, _focus;

  /// Text of [page], or null while it loads (listeners are told when it's in).
  PdfPageText? textOf(int page) {
    final t = _texts[page];
    if (t == null && _loading.add(page)) _fetch(page);
    return t;
  }

  Future<void> _fetch(int page) async {
    PdfPageText text;
    try {
      text = await _load(page);
    } catch (_) {
      text = PdfPageText(pageNumber: page + 1, fullText: '', charRects: const [], fragments: const []);
    }
    if (_disposed) return;
    _texts[page] = text;
    _resolve();
    notifyListeners();
  }

  void _resolve() {
    TextCaret? caret(PagePoint? p) {
      if (p == null) return null;
      final t = textOf(p.page);
      return t == null ? null : (page: p.page, index: caretAt(t, p.point));
    }

    if (_anchorAt != null) _anchor ??= caret(_anchorAt);
    if (_focusAt != null) _focus ??= caret(_focusAt);
  }

  void select(PagePoint from, PagePoint to) {
    if (from != _anchorAt) {
      _anchorAt = from;
      _anchor = null;
    }
    _focusAt = to;
    _focus = null;
    _resolve();
    notifyListeners();
  }

  /// Selects the word at [p]; false if there is no text there.
  bool selectWord(PagePoint p) {
    final t = textOf(p.page);
    if (t == null) return false;
    final i = charAt(t, p.point);
    if (i < 0) return false;
    final (start, end) = wordAround(t.fullText, i);
    _anchorAt = _focusAt = null;
    _anchor = (page: p.page, index: start);
    _focus = (page: p.page, index: end);
    notifyListeners();
    return true;
  }

  void clear() {
    if (_anchorAt == null && _anchor == null) return;
    _anchorAt = _focusAt = null;
    _anchor = _focus = null;
    notifyListeners();
  }

  /// The two ends in reading order, or null if nothing is selected.
  (TextCaret, TextCaret)? get range {
    final a = _anchor, b = _focus;
    if (a == null || b == null || a == b) return null;
    final forward = a.page < b.page || (a.page == b.page && a.index < b.index);
    return forward ? (a, b) : (b, a);
  }

  bool get isEmpty => range == null;

  static (int, int) _onPage((TextCaret, TextCaret) r, int page, int length) => (
    page == r.$1.page ? r.$1.index : 0,
    page == r.$2.page ? r.$2.index : length,
  );

  /// Highlight boxes on [page], one per line where possible.
  List<PdfRect> rectsOn(int page) {
    final r = range;
    if (r == null || page < r.$1.page || page > r.$2.page) return const [];
    final t = textOf(page);
    if (t == null) return const [];
    final (start, end) = _onPage(r, page, t.fullText.length);
    return lineRects(t, start, end);
  }

  /// The selected text (loads pages that haven't been shown yet).
  Future<String> text() async {
    final r = range;
    if (r == null) return '';
    final parts = <String>[];
    for (var page = r.$1.page; page <= r.$2.page; page++) {
      try {
        final full = (_texts[page] ?? await _load(page)).fullText;
        final (start, end) = _onPage(r, page, full.length);
        parts.add(full.substring(start, end));
      } catch (_) {} // unreadable page: copy the rest
    }
    return parts.where((s) => s.isNotEmpty).join('\n');
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

// These work on PdfPageText.charRects, where all characters of a line share
// the line's top and bottom (or left and right for vertical text). Fragments
// aren't used: their indexes drift on pages with blank lines.

int _count(PdfPageText t) => math.min(t.fullText.length, t.charRects.length);

/// Index of the character under [p], or -1.
int charAt(PdfPageText t, PdfPoint p) {
  for (var i = 0, n = _count(t); i < n; i++) {
    final r = t.charRects[i];
    if (r.isNotEmpty && r.containsPoint(p)) return i;
  }
  return -1;
}

/// The text position nearest to [p].
int caretAt(PdfPageText t, PdfPoint p) {
  // Being on the same line counts far more than being close sideways, so
  // dragging past the end of a line stays on that line.
  const lineWeight = 20.0;
  var best = -1;
  var bestDist = double.infinity;
  for (var i = 0, n = _count(t); i < n; i++) {
    final r = t.charRects[i];
    if (r.isEmpty) continue;
    final dx = math.max(0.0, math.max(r.left - p.x, p.x - r.right));
    final dy = math.max(0.0, math.max(r.bottom - p.y, p.y - r.top));
    final d = dx + dy * lineWeight;
    if (d < bestDist) {
      bestDist = d;
      best = i;
      if (d == 0) break;
    }
  }
  if (best < 0) return 0;
  final c = t.charRects[best].center;
  final (x, y) = _direction(t, best);
  return (p.x - c.x) * x + (p.y - c.y) * y > 0 ? best + 1 : best;
}

bool _sameRow(PdfRect a, PdfRect b) => a.top == b.top && a.bottom == b.bottom;
bool _sameColumn(PdfRect a, PdfRect b) => a.left == b.left && a.right == b.right;

/// Reading direction at character [i], from its neighbor on the same line.
(double, double) _direction(PdfPageText t, int i) {
  final r = t.charRects[i];
  for (final (j, sign) in [(i + 1, 1.0), (i - 1, -1.0)]) {
    if (j < 0 || j >= _count(t)) continue;
    final o = t.charRects[j];
    if (o.isEmpty) continue;
    if (_sameRow(r, o)) return ((o.center.x - r.center.x) * sign < 0 ? -1 : 1, 0);
    if (_sameColumn(r, o)) return (0, (o.center.y - r.center.y) * sign > 0 ? 1 : -1);
  }
  return (1, 0);
}

/// Boxes covering characters [start] to [end] (exclusive), joined per line.
List<PdfRect> lineRects(PdfPageText t, int start, int end) {
  final out = <PdfRect>[];
  for (var i = start, n = math.min(end, _count(t)); i < n; i++) {
    final r = t.charRects[i];
    if (r.isEmpty) continue;
    final last = out.lastOrNull;
    if (last != null && (_sameRow(last, r) || _sameColumn(last, r))) {
      out.last = PdfRect(
        math.min(last.left, r.left),
        math.max(last.top, r.top),
        math.max(last.right, r.right),
        math.min(last.bottom, r.bottom),
      );
    } else {
      out.add(r);
    }
  }
  return out;
}

final _wordChar = RegExp(r"[\p{L}\p{M}\p{N}_'’-]", unicode: true);

/// Start and end of the word containing character [i] (or just that character).
(int, int) wordAround(String s, int i) {
  bool isWord(int k) => _wordChar.hasMatch(s[k]);
  if (!isWord(i)) return (i, i + 1);
  var start = i, end = i + 1;
  while (start > 0 && isWord(start - 1)) {
    start--;
  }
  while (end < s.length && isWord(end)) {
    end++;
  }
  return (start, end);
}
