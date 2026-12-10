import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'library_store.dart';
import 'models.dart';
import 'storage.dart';

/// Library packages: a zip with the PDFs (optional) and everything the reader
/// knows about them (progress, bookmarks, bookshelves, covers), to move a
/// library to another device or share it with someone.
///
/// Layout: `stoneworks.json` (the manifest), `pdfs/<book id>/<file name>`,
/// `covers/<file name>`.
const packageExtension = '.stoneworks.zip';
const _manifestName = 'stoneworks.json';
const _format = 'stoneworks-library-package';

/// What [exportPackage] wrote.
typedef ExportResult = ({int books, int pdfs, int missing});

/// Writes [books] (with the bookshelves and libraries they are in) to a
/// package at [dest]. PDFs that can't be found are listed without a file.
Future<ExportResult> exportPackage(List<Book> books, String dest, {bool includePdfs = true}) async {
  final libIds = {for (final b in books) b.libraryId};
  final shelfIds = {for (final b in books) ...b.collections};
  final shelves = library.collections.where((c) => shelfIds.contains(c.id)).toList();
  final files = <(String, String, bool)>[]; // (source, entry name, compress)
  var pdfs = 0, missing = 0;

  String? cover(String? path) {
    if (path == null || !File(path).existsSync()) return null;
    final name = 'covers/${p.basename(path)}';
    files.add((path, name, true));
    return name;
  }

  final manifest = {
    'format': _format,
    'version': 1,
    'exported': DateTime.now().toIso8601String(),
    'libraries': [
      for (final l in library.libraries)
        if (libIds.contains(l.id)) l.toJson(),
    ],
    'collections': [
      for (final c in shelves) {...c.toJson(), 'coverImage': null, 'coverFile': cover(c.coverImage)},
    ],
    'books': [
      for (final b in books)
        {
          ...b.toJson(),
          'sourcePath': null, // only means something on this device
          'coverImage': null,
          'coverFile': cover(b.coverImage),
          'file': () {
            if (!includePdfs) return null;
            if (!File(b.path).existsSync()) {
              missing++;
              return null;
            }
            pdfs++;
            final name = 'pdfs/${b.id}/${p.basename(b.path)}';
            files.add((b.path, name, false)); // PDFs are compressed already
            return name;
          }(),
        },
    ],
  };
  final json = utf8.encode(const JsonEncoder.withIndent(' ').convert(manifest));

  await Isolate.run(() async {
    final part = '$dest.part';
    final zip = ZipFileEncoder()..create(part);
    try {
      zip.addArchiveFile(ArchiveFile.bytes(_manifestName, json));
      for (final (src, name, compress) in files) {
        await zip.addFile(File(src), name, compress ? ZipFileEncoder.gzip : ZipFileEncoder.store);
      }
      await zip.close();
      if (File(dest).existsSync()) File(dest).deleteSync();
      File(part).renameSync(dest);
    } catch (_) {
      try {
        await zip.close();
      } catch (_) {}
      try {
        File(part).deleteSync();
      } catch (_) {}
      rethrow;
    }
  });
  return (books: books.length, pdfs: pdfs, missing: missing);
}

/// What [importPackage] did.
typedef ImportResult = ({int added, int updated, int missing});

class PackageException implements Exception {
  PackageException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Reads a package into the library. Books already in the library (same
/// content) are updated: newer reading progress wins, bookmarks and
/// bookshelves are added. New PDFs are kept in the app's storage. Libraries
/// and bookshelves are matched by id, then by name.
Future<ImportResult> importPackage(String zipPath) async {
  final staging = Directory(p.join(appDataDir.path, 'import_${DateTime.now().microsecondsSinceEpoch}'));
  try {
    final manifestText = await Isolate.run(() => _unpack(zipPath, staging.path));
    final Map<String, dynamic> m;
    try {
      m = (jsonDecode(manifestText) as Map).cast<String, dynamic>();
    } catch (_) {
      throw PackageException('This is not a Stoneworks library package.');
    }
    if (m['format'] != _format) throw PackageException('This is not a Stoneworks library package.');
    return await _merge(m, staging.path);
  } finally {
    try {
      staging.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// Extracts the manifest and the files it names into [outDir]. Returns the
/// manifest's text. Entries outside the package's own folders are ignored.
Future<String> _unpack(String zipPath, String outDir) async {
  final input = InputFileStream(zipPath);
  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(input);
    } catch (_) {
      throw PackageException('This file is not a zip package.');
    }
    final manifest = archive.find(_manifestName);
    if (manifest == null) throw PackageException('This is not a Stoneworks library package.');
    final text = utf8.decode(manifest.readBytes() ?? const []);
    for (final f in archive.files) {
      if (!f.isFile || !(f.name.startsWith('pdfs/') || f.name.startsWith('covers/'))) continue;
      final out = p.normalize(p.join(outDir, f.name));
      if (!p.isWithin(outDir, out)) continue;
      Directory(p.dirname(out)).createSync(recursive: true);
      final stream = OutputFileStream(out);
      try {
        f.writeContent(stream);
      } finally {
        await stream.close();
      }
    }
    return text;
  } finally {
    await input.close();
  }
}

Future<ImportResult> _merge(Map<String, dynamic> m, String staging) async {
  List<Map<String, dynamic>> list(String key) =>
      ((m[key] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();

  /// The extracted file an entry name points at, if it is there.
  String? staged(Object? name) {
    if (name is! String) return null;
    final f = p.normalize(p.join(staging, name));
    return p.isWithin(staging, f) && File(f).existsSync() ? f : null;
  }

  final thumbs = Directory(p.join(appDataDir.path, 'thumbs'));

  /// Moves an extracted cover image to the app's covers folder.
  String? keepCover(Object? name, String prefix) {
    final src = staged(name);
    if (src == null) return null;
    thumbs.createSync(recursive: true);
    final dest = p.join(
      thumbs.path,
      '${prefix}_cover_${DateTime.now().microsecondsSinceEpoch}${p.extension(src).toLowerCase()}',
    );
    File(src).renameSync(dest);
    return dest;
  }

  /// Moves an extracted PDF into the app's storage for book [id].
  String keepPdf(String src, String id) {
    final dir = Directory(p.join(library.copiesDir.path, id))..createSync(recursive: true);
    final dest = p.join(dir.path, p.basename(src));
    if (File(dest).existsSync()) File(dest).deleteSync();
    File(src).renameSync(dest);
    return dest;
  }

  // Libraries: same id, else same name, else a new one.
  final libMap = <String, String>{};
  final newLibs = <String>{};
  for (final j in list('libraries')) {
    final id = j['id'] as String;
    final name = j['name'] as String? ?? 'Library';
    final hit =
        library.libraryById(id) ??
        library.libraries.where((l) => l.name.trim().toLowerCase() == name.trim().toLowerCase()).firstOrNull;
    if (hit != null) {
      libMap[id] = hit.id;
    } else {
      final l = Library(id: library.libraries.any((l) => l.id == id) ? newId() : id, name: name);
      library.libraries.add(l);
      libMap[id] = l.id;
      newLibs.add(l.id);
    }
  }
  String mapLib(String id) => libMap[id] ?? library.targetLibraryId;

  var added = 0, updated = 0, missing = 0;
  final shelfMap = <String, String>{};
  final newShelfPositions = <Collection, int?>{};

  library.keepShelfSlots(() {
    // Bookshelves: same id, else same name in the same library, else new.
    for (final j in list('collections')) {
      final id = j['id'] as String;
      final libId = mapLib(j['library'] as String? ?? '');
      final name = j['name'] as String? ?? '';
      final hit =
          library.collectionById(id) ??
          library.collections
              .where((c) => c.libraryId == libId && c.name.trim().toLowerCase() == name.trim().toLowerCase())
              .firstOrNull;
      if (hit != null) {
        shelfMap[id] = hit.id;
        continue;
      }
      final c = Collection(id: id, name: name, libraryId: libId, coverImage: keepCover(j['coverFile'], id));
      library.collections.add(c);
      shelfMap[id] = c.id;
      if (newLibs.contains(libId)) newShelfPositions[c] = j['position'] as int?;
    }

    for (final j in list('books')) {
      final fp = j['fingerprint'] as String? ?? '';
      final pdf = staged(j['file']);
      final incoming = Book.fromJson(j);
      final existing = fp.isEmpty ? null : library.books.where((b) => b.fingerprint == fp).firstOrNull;

      if (existing != null) {
        if (pdf != null && !File(existing.path).existsSync()) {
          existing
            ..path = keepPdf(pdf, existing.id)
            ..missing = false;
        }
        final newer =
            incoming.lastOpened != null &&
            (existing.lastOpened == null || incoming.lastOpened!.isAfter(existing.lastOpened!));
        if (newer) {
          existing
            ..lastOpened = incoming.lastOpened
            ..lastPage = incoming.lastPage
            ..pageOffset = incoming.pageOffset
            ..finished = incoming.finished;
        }
        if (existing.pageCount == 0) existing.pageCount = incoming.pageCount;
        if ((existing.customTitle ?? '').trim().isEmpty) existing.customTitle = incoming.customTitle;
        for (final bm in incoming.bookmarks) {
          final dup = existing.bookmarks.any(
            (e) => e.id == bm.id || (e.page == bm.page && e.label == bm.label && (e.offset - bm.offset).abs() < 0.01),
          );
          if (!dup) existing.bookmarks.add(bm);
        }
        for (final id in incoming.collections) {
          final shelf = library.collectionById(shelfMap[id] ?? id);
          if (shelf != null && shelf.libraryId == existing.libraryId) existing.collections.add(shelf.id);
        }
        if (existing.coverImage == null && incoming.coverPage == existing.coverPage) {
          existing.coverImage = keepCover(j['coverFile'], existing.id);
        }
        updated++;
        continue;
      }

      final libId = mapLib(incoming.libraryId);
      final id = library.byId(incoming.id) == null ? incoming.id : newId();
      final book = Book.fromJson({
        ...j,
        'id': id,
        'library': libId,
        'path': pdf != null ? keepPdf(pdf, id) : incoming.path,
        'coverImage': keepCover(j['coverFile'], id),
        'collections': [
          for (final c in incoming.collections)
            if (library.collectionById(shelfMap[c] ?? c) case final s? when s.libraryId == libId) s.id,
        ],
      });
      book.missing = library.canCheckFiles && !File(book.path).existsSync();
      if (book.missing) missing++;
      library.books.add(book);
      library.ignored.remove(book.fingerprint);
      added++;
    }
  });

  // A library that came in whole keeps its own mix of shelves and books.
  if (newShelfPositions.isNotEmpty) {
    newShelfPositions.forEach((c, pos) => c.position = pos);
    library.changed();
  }
  return (added: added, updated: updated, missing: missing);
}

/// A file name for a package of [name].
String packageFileName(String name) {
  final safe = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
  return '${safe.isEmpty ? 'Library' : safe}$packageExtension';
}
