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
