import 'package:flutter/foundation.dart';

import 'library_store.dart';
import 'models.dart';
import 'reader/reader_controller.dart';
import 'settings.dart';

/// Open documents, shown as tabs. Index -1 is the library.
class TabsController extends ChangeNotifier {
  final tabs = <ReaderController>[];
  int active = -1;

  @override
  void notifyListeners() {
    settings
      ..openTabs = [for (final t in tabs) t.book.id]
      ..activeTab = active
      ..persist();
    super.notifyListeners();
  }

  /// Re-opens the tabs from the last session.
  void restore() {
    for (final id in settings.openTabs) {
      final b = library.byId(id);
      if (b != null && !b.missing) open(b);
    }
    final idx = settings.activeTab;
    activate(idx < tabs.length ? idx : tabs.length - 1);
  }

  ReaderController? get current => active >= 0 && active < tabs.length ? tabs[active] : null;

  void open(Book book) {
    final existing = tabs.indexWhere((t) => t.book.id == book.id);
    if (existing >= 0) {
      active = existing;
    } else {
      final c = ReaderController(book)..open();
      tabs.add(c);
      active = tabs.length - 1;
    }
    notifyListeners();
  }

  /// Opens [book] at occurrence [nth] of [query] on [page] (0-based), with
  /// the reader's search set to [query].
  void openAtSearchHit(Book book, String query, int page, int nth) {
    final existing = tabs.indexWhere((t) => t.book.id == book.id);
    final before = ViewPos(book.lastPage, book.pageOffset);
    if (existing < 0) {
      // Start the new tab on that page rather than at the old position;
      // Back returns to where the book was being read.
      book
        ..lastPage = page
        ..pageOffset = 0;
    }
    open(book);
    final c = current;
    if (c == null) return;
    if (existing < 0 && before.page != page) c.backStack.add(before);
    c.showSearchResult(query, page, nth, record: existing >= 0);
  }

  ReaderController? tabOf(Book book) => tabs.where((t) => t.book.id == book.id).firstOrNull;

  /// Runs [change], which replaces [book]'s file, with the book's tab (if
  /// any) closed around it; the tab then shows the new file at the same place.
  Future<T> reloadAround<T>(Book book, Future<T> Function() change) async {
    final i = tabs.indexWhere((t) => t.book.id == book.id);
    if (i < 0) return change();
    final old = tabs[i];
    final fresh = ReaderController(book);
    tabs[i] = fresh;
    old.close();
    notifyListeners();
    await old.released;
    try {
      return await change();
    } finally {
      fresh.open();
    }
  }

  void activate(int index) {
    active = index.clamp(-1, tabs.length - 1);
    notifyListeners();
  }

  void showLibrary() => activate(-1);

  void close(int index) {
    if (index < 0 || index >= tabs.length) return;
    final c = tabs.removeAt(index);
    c.close();
    if (active >= tabs.length || active == index) {
      active = tabs.isEmpty ? -1 : (index > 0 ? index - 1 : 0);
      if (tabs.isEmpty) active = -1;
    } else if (active > index) {
      active--;
    }
    notifyListeners();
  }

  void closeBook(Book book) {
    final i = tabs.indexWhere((t) => t.book.id == book.id);
    if (i >= 0) close(i);
  }

  void cycle(int delta) {
    final n = tabs.length + 1; // + library
    activate(((active + 1 + delta) % n + n) % n - 1);
  }

  Future<void> saveAll() async {
    await library.flush();
  }
}

final tabs = TabsController();
