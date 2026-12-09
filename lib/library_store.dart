import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'models.dart';
import 'settings.dart';
import 'storage.dart';

/// Fingerprint = SHA-1 over (file size + first 64 KiB + last 64 KiB).
/// Cheap to compute even for huge files, and survives moves/renames.
Future<(String, int)?> fingerprintFile(String path) => Isolate.run(() => _fingerprintSync(path));

(String, int)? _fingerprintSync(String path) {
  try {
    final raf = File(path).openSync();
    try {
      final len = raf.lengthSync();
      const chunk = 64 * 1024;
      final head = raf.readSync(chunk);
      List<int> tail = const [];
      if (len > chunk) {
        raf.setPositionSync(len > 2 * chunk ? len - chunk : chunk);
        tail = raf.readSync(chunk);
      }
      final digest = sha1.convert([...'$len:'.codeUnits, ...head, ...tail]);
      return (digest.toString(), len);
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return null;
  }
}

/// Recursively lists PDFs under [dir], skipping hidden and system folders.
Future<List<String>> findPdfs(String dir) => Isolate.run(() {
  final out = <String>[];
  void walk(Directory d, int depth) {
    if (depth > 12) return;
    List<FileSystemEntity> entries;
    try {
      entries = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in entries) {
      final name = p.basename(e.path);
      if (name.startsWith('.') || name.startsWith(r'$')) continue;
      if (e is Directory) {
        if (name == 'Android' && depth == 0) continue; // app-private data on phones
        walk(e, depth + 1);
      } else if (e is File && name.toLowerCase().endsWith('.pdf')) {
        out.add(e.path);
      }
    }
  }

  walk(Directory(dir), 0);
  return out;
});

String _norm(String path) {
  final n = p.normalize(p.absolute(path));
  return Platform.isWindows ? n.toLowerCase() : n;
}

class LibraryStore extends ChangeNotifier {
  final List<Book> books = [];
  final List<Collection> collections = [];

  /// Separate libraries, each with its own books and shelves. Never empty
  /// after [load].
  final List<Library> libraries = [];

  /// Fingerprints of books the user removed, so watched-folder scans
  /// do not add them back.
  final Set<String> ignored = {};

  /// False on Android until "All files access" is granted. While false we
  /// cannot tell a missing file from an unreadable one, so nothing is flagged.
  bool canCheckFiles = true;

  late final _saver = DebouncedSaver(_save);

  Future<void> load() async {
    final j = await readJson('library.json');
    if (j == null) {
      _ensureLibrary();
      return;
    }
    books
      ..clear()
      ..addAll(((j['books'] as List?) ?? []).map((e) => Book.fromJson((e as Map).cast<String, dynamic>())));
    collections
      ..clear()
      ..addAll(((j['collections'] as List?) ?? []).map((e) => Collection.fromJson((e as Map).cast<String, dynamic>())));
    ignored
      ..clear()
      ..addAll(((j['ignored'] as List?) ?? []).cast<String>());
    libraries
      ..clear()
      ..addAll(((j['libraries'] as List?) ?? []).map((e) => Library.fromJson((e as Map).cast<String, dynamic>())));
    _ensureLibrary();
  }

  /// Makes sure there is a library and that every book and shelf is in one
  /// (data from before libraries existed goes into "My library").
  void _ensureLibrary() {
    if (libraries.isEmpty) libraries.add(Library(id: newId(), name: 'My library'));
    final ids = {for (final l in libraries) l.id};
    for (final b in books) {
      if (!ids.contains(b.libraryId)) b.libraryId = libraries.first.id;
    }
    for (final c in collections) {
      if (!ids.contains(c.libraryId)) c.libraryId = libraries.first.id;
    }
  }

  // ---- libraries ----

  static const allLibraries = ':all';

  /// Showing every library at once.
  bool get showingAll => settings.currentLibrary == allLibraries;

  /// The library on screen (null while showing all of them).
  Library? get current {
    if (showingAll) return null;
    return libraryById(settings.currentLibrary) ?? libraries.firstOrNull;
  }

  /// Where new books and shelves go.
  String get targetLibraryId => (current ?? libraries.first).id;

  String get viewName => current?.name ?? 'All libraries';

  Library? libraryById(String id) => libraries.where((l) => l.id == id).firstOrNull;

  bool bookInView(Book b) => showingAll || b.libraryId == current?.id;
  bool shelfInView(Collection c) => showingAll || c.libraryId == current?.id;

  void showLibrary(String id) => settings.update((s) => s.currentLibrary = id);

  Library addLibrary(String name) {
    _ensureLibrary();
    final l = Library(id: newId(), name: name);
    libraries.add(l);
    changed();
    return l;
  }

  /// Deletes [lib]; its books and shelves move to [moveTo].
  void deleteLibrary(Library lib, Library moveTo) {
    if (lib == moveTo || libraries.length < 2) return;
    for (final c in collections.where((c) => c.libraryId == lib.id)) {
      c
        ..libraryId = moveTo.id
        ..position = null;
    }
    for (final b in books.where((b) => b.libraryId == lib.id)) {
      b.libraryId = moveTo.id;
    }
    libraries.remove(lib);
    if (settings.currentLibrary == lib.id) showLibrary(moveTo.id);
    changed();
  }

  /// Moves [list] into library [libraryId]; they leave shelves of other libraries.
  void moveToLibrary(Iterable<Book> list, String libraryId) {
    final moving = list.where((b) => b.libraryId != libraryId).toList();
    if (moving.isEmpty) return;
    keepShelfSlots(() {
      for (final b in moving) {
        b.libraryId = libraryId;
        b.collections.removeWhere((id) => collectionById(id)?.libraryId != libraryId);
      }
    });
  }

  /// Puts [list] on [shelf] (moving them into its library if needed).
  /// Returns the books that were not on it yet.
  List<Book> putOnShelf(Iterable<Book> list, Collection shelf) {
    var added = <Book>[];
    keepShelfSlots(() {
      for (final b in list) {
        if (b.libraryId != shelf.libraryId) {
          b.libraryId = shelf.libraryId;
          b.collections.removeWhere((id) => collectionById(id)?.libraryId != shelf.libraryId);
        }
      }
      added = list.where((b) => b.collections.add(shelf.id)).toList();
    });
    return added;
  }

  Future<void> _save() => writeJson('library.json', {
    'version': 1,
    'books': books.map((b) => b.toJson()).toList(),
    'collections': collections.map((c) => c.toJson()).toList(),
    'ignored': ignored.toList(),
    'libraries': libraries.map((l) => l.toJson()).toList(),
  });

  /// Call after mutating a book or collection.
  void changed() {
    notifyListeners();
    _saver.schedule();
  }

  Future<void> flush() => _saver.flush();

  Book? byId(String id) => books.where((b) => b.id == id).firstOrNull;

  Book? byPath(String path) {
    final n = _norm(path);
    return books.where((b) => _norm(b.path) == n).firstOrNull;
  }

  /// Re-checks which files still exist. Returns how many are missing.
  int refreshMissing() {
    var count = 0;
    for (final b in books) {
      b.missing = canCheckFiles && !File(b.path).existsSync();
      if (b.missing) count++;
    }
    notifyListeners();
    return count;
  }

  int get missingCount => books.where((b) => b.missing).length;

  /// Adds a PDF to the library (or finds the existing entry for it).
  /// If the file is a moved copy of a book whose file went missing, the old
  /// entry is re-linked so progress and bookmarks are kept.
  Future<Book?> importFile(String path, {bool fromScan = false}) async {
    path = p.normalize(p.absolute(path));
    final known = byPath(path);
    if (known != null) {
      if (known.missing) {
        known.missing = false;
        changed();
      }
      return known;
    }
    final fp = await fingerprintFile(path);
    if (fp == null) return null;
    final (hash, size) = fp;

    final sameContent = books.where((b) => b.fingerprint == hash).toList();
    if (sameContent.isNotEmpty) {
      // Prefer re-linking an entry whose file is gone.
      final lost = sameContent.where((b) => !File(b.path).existsSync()).firstOrNull;
      if (lost != null) {
        _relink(lost, path, hash, size);
        return lost;
      }
      return sameContent.first; // a duplicate copy: reuse the existing entry
    }

    // Same file name as a missing book, but edited (e.g. annotations saved): relink.
    final name = p.basename(path).toLowerCase();
    final byName = books.where((b) => b.missing && p.basename(b.path).toLowerCase() == name).toList();
    if (byName.length == 1) {
      _relink(byName.first, path, hash, size);
      return byName.first;
    }

    if (fromScan && ignored.contains(hash)) return null;
    ignored.remove(hash);

    final book = Book(
      id: newId(),
      path: path,
      title: p.basenameWithoutExtension(path),
      fileSize: size,
      fingerprint: hash,
      added: DateTime.now(),
      libraryId: libraries.isEmpty ? '' : targetLibraryId,
    );
    keepShelfSlots(() => books.add(book));
    if (settings.keepCopies) await keepCopy(book);
    return book;
  }

  // ---- PDFs kept in the app ----

  /// Where PDFs kept in the app live: one folder per book, holding the file
  /// under its own name (so re-linking keeps the title).
  Directory get copiesDir => Directory(p.join(appDataDir.path, 'books'));

  /// [b]'s file is a copy kept in the app.
  bool isAppCopy(Book b) => p.isWithin(_norm(copiesDir.path), _norm(b.path));

  /// Copies [b]'s PDF into the app and points the book at the copy.
  /// Returns false if it already is a copy or the file can't be read.
  Future<bool> keepCopy(Book b) async {
    if (isAppCopy(b) || !File(b.path).existsSync()) return false;
    final dir = Directory(p.join(copiesDir.path, b.id));
    final dest = p.join(dir.path, p.basename(b.path));
    try {
      await dir.create(recursive: true);
      await File(b.path).copy('$dest.part');
      await File('$dest.part').rename(dest);
    } catch (_) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
      return false;
    }
    b
      ..path = dest
      ..missing = false;
    changed();
    return true;
  }

  /// Total size in bytes of the PDFs kept in the app, and how many there are.
  (int, int) appCopiesSize() {
    var bytes = 0, count = 0;
    for (final b in books.where(isAppCopy)) {
      try {
        bytes += File(b.path).lengthSync();
        count++;
      } catch (_) {}
    }
    return (bytes, count);
  }

  void _deleteAppCopy(Book b) {
    if (!isAppCopy(b)) return;
    try {
      File(b.path).parent.deleteSync(recursive: true);
    } catch (_) {}
  }

  void _relink(Book b, String path, String hash, int size) {
    b
      ..path = path
      ..title = p.basenameWithoutExtension(path)
      ..fingerprint = hash
      ..fileSize = size
      ..missing = false;
    changed();
  }

  /// Points [book] at a new file chosen by the user. Returns false if the
  /// content differs and [force] is not set.
  Future<bool> relinkManually(Book book, String path, {bool force = false}) async {
    final fp = await fingerprintFile(path);
    if (fp == null) return false;
    if (fp.$1 != book.fingerprint && !force) return false;
    _relink(book, p.normalize(p.absolute(path)), fp.$1, fp.$2);
    return true;
  }

  /// Imports every PDF in [folder]. Returns (added, relinked).
  Future<(int, int)> scanFolder(String folder, {bool fromScan = false}) async {
    final before = books.length;
    final missingBefore = books.where((b) => b.missing).toSet();
    final files = await findPdfs(folder);
    for (final f in files) {
      await importFile(f, fromScan: fromScan);
    }
    final relinked = missingBefore.where((b) => !b.missing).length;
    return (books.length - before, relinked);
  }

  /// Takes [book] out of the library. Its PDF is deleted only if it is a
  /// copy kept in the app ([isAppCopy]).
  void remove(Book book) {
    keepShelfSlots(() => books.remove(book));
    _deleteAppCopy(book);
    ignored.add(book.fingerprint);
    changed();
  }

  /// [list] in the library's current sort order ([SettingsStore.sort]).
  List<Book> sorted(Iterable<Book> list) {
    final out = list.toList();
    switch (settings.sort) {
      case 'custom': // the user's own order; books not placed yet come first
        out.sort((a, b) {
          final pa = a.position ?? -1, pb = b.position ?? -1;
          if (pa != pb) return pa.compareTo(pb);
          return b.added.compareTo(a.added);
        });
      case 'title':
        out.sort((a, b) => a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase()));
      case 'added':
        out.sort((a, b) => b.added.compareTo(a.added));
      case 'progress':
        out.sort((a, b) => b.progress.compareTo(a.progress));
      default: // recent: reading history first, then newest additions
        out.sort((a, b) {
          final la = a.lastOpened, lb = b.lastOpened;
          if (la != null && lb != null) return lb.compareTo(la);
          if (la != null) return -1;
          if (lb != null) return 1;
          return b.added.compareTo(a.added);
        });
    }
    return out;
  }

  /// The Bookshelves page of library [libraryId] (null: every library, one
  /// after the other): books on no shelf, with the shelves mixed in at their
  /// slots ([Collection.position]; shelves without one go first).
  List<Object> shelfPage({String? libraryId, bool Function(Book)? bookFilter, bool Function(Collection)? shelfFilter}) {
    if (libraryId == null) {
      return [
        for (final l in libraries) ...shelfPage(libraryId: l.id, bookFilter: bookFilter, shelfFilter: shelfFilter),
      ];
    }
    final out = <Object>[
      ...sorted(books.where((b) => b.libraryId == libraryId && b.collections.isEmpty && (bookFilter?.call(b) ?? true))),
    ];
    final shelves = [
      for (final c in collections)
        if (c.libraryId == libraryId && (shelfFilter?.call(c) ?? true)) c,
    ];
    final unplaced = shelves.where((c) => c.position == null).toList();
    final placed = shelves.where((c) => c.position != null).toList()
      ..sort((a, b) => a.position!.compareTo(b.position!));
    for (final (i, c) in unplaced.indexed) {
      out.insert(i < out.length ? i : out.length, c);
    }
    for (final c in placed) {
      out.insert(c.position! < out.length ? c.position! : out.length, c);
    }
    return out;
  }

  /// Runs [change] (which may add or remove books or shelves, or take books
  /// off / put books on shelves) so that the Bookshelves page keeps its
  /// arrangement: every shelf stays right after the book it followed (or at
  /// the start), so new books, removed books and gaps never make a book jump
  /// past a shelf. New shelves go first.
  void keepShelfSlots(void Function() change) {
    final before = {for (final l in libraries) l.id: shelfPage(libraryId: l.id)};
    final oldShelves = collections.toSet();
    change();
    for (final l in libraries) {
      final after = shelfPage(libraryId: l.id);
      final present = after.toSet();
      // Each shelf follows the nearest book before it that is still on the
      // page (null: the start of the page).
      final following = <Book?, List<Collection>>{};
      final placed = <Collection>{};
      Book? anchor;
      for (final o in before[l.id] ?? const <Object>[]) {
        if (!present.contains(o)) continue;
        if (o is Book) {
          anchor = o;
        } else if (o is Collection) {
          following.putIfAbsent(anchor, () => []).add(o);
          placed.add(o);
        }
      }
      final page = <Object>[
        for (final c in after.whereType<Collection>())
          if (!oldShelves.contains(c) || !placed.contains(c)) c,
        ...?following[null],
        for (final b in after.whereType<Book>()) ...[b, ...?following[b]],
      ];
      for (final (i, o) in page.indexed) {
        if (o is Collection) o.position = i;
      }
    }
    changed();
  }

  /// A new collection; its shelf goes first on its library's Bookshelves page.
  Collection addCollection(String name, {String? libraryId}) {
    final c = Collection(id: newId(), name: name, libraryId: libraryId ?? targetLibraryId);
    keepShelfSlots(() => collections.add(c));
    return c;
  }

  Collection? collectionById(String id) => collections.where((c) => c.id == id).firstOrNull;

  /// Books in collection [c].
  Iterable<Book> booksIn(Collection c) => books.where((b) => b.collections.contains(c.id));

  /// Puts the collections in [order] (some or all of them) in that order,
  /// in the places those collections hold; the others stay where they are.
  void reorderCollections(List<Collection> order) {
    final ids = {for (final c in order) c.id};
    var k = 0;
    for (var i = 0; i < collections.length && k < order.length; i++) {
      if (ids.contains(collections[i].id)) collections[i] = order[k++];
    }
    changed();
  }

  /// Imports the PDFs at [paths] (files, or folders searched recursively).
  /// Returns the books, in order, without duplicates.
  Future<List<Book>> importPaths(List<String> paths) async {
    final out = <Book>[];
    for (final path in paths) {
      final files = Directory(path).existsSync()
          ? await findPdfs(path)
          : [if (path.toLowerCase().endsWith('.pdf')) path];
      for (final f in files) {
        final b = await importFile(f);
        if (b != null && !out.contains(b)) out.add(b);
      }
    }
    return out;
  }

  void deleteCollection(Collection c) => keepShelfSlots(() => _deleteCollection(c));

  void _deleteCollection(Collection c) {
    collections.remove(c);
    final cover = c.coverImage;
    if (cover != null) {
      try {
        File(cover).deleteSync();
      } catch (_) {}
    }
    for (final b in books) {
      b.collections.remove(c.id);
    }
    changed();
  }
}

final library = LibraryStore();
