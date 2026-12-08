import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdf_reader/library_package.dart';
import 'package:pdf_reader/library_store.dart';
import 'package:pdf_reader/models.dart';
import 'package:pdf_reader/settings.dart';
import 'package:pdf_reader/storage.dart';

void main() {
  late Directory tmp;
  late String pdfPath;

  void resetLibrary() {
    appDataDir = Directory(p.join(tmp.path, 'data${DateTime.now().microsecondsSinceEpoch}'))..createSync();
    library.books.clear();
    library.collections.clear();
    library.libraries
      ..clear()
      ..add(Library(id: 'L1', name: 'Home'));
    library.ignored.clear();
    settings
      ..currentLibrary = 'L1'
      ..keepCopies = false;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('package_test');
    pdfPath = p.join(tmp.path, 'src', 'Rulebook.pdf');
    File(pdfPath)
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.generate(200000, (i) => i % 251));
    resetLibrary();
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('keep PDFs in the app: imports copy the file, removing deletes the copy', () async {
    settings.keepCopies = true;
    final book = (await library.importFile(pdfPath))!;
    expect(library.isAppCopy(book), isTrue);
    expect(p.basename(book.path), 'Rulebook.pdf');
    expect(File(book.path).lengthSync(), 200000);
    // Adding the original again finds the same book.
    expect(await library.importFile(pdfPath), same(book));
    expect(library.books, hasLength(1));
    library.remove(book);
    expect(File(book.path).existsSync(), isFalse);
    expect(File(pdfPath).existsSync(), isTrue, reason: 'the original is never touched');
  });

  test('off by default: books only link to the file', () async {
    expect(SettingsStore().keepCopies, isFalse);
    final book = (await library.importFile(pdfPath))!;
    expect(library.isAppCopy(book), isFalse);
    expect(book.path, p.normalize(p.absolute(pdfPath)));
  });

  test('package round trip: new device, then merging into an existing library', () async {
    final book = (await library.importFile(pdfPath))!;
    final shelf = library.addCollection('Draw Steel');
    library.putOnShelf([book], shelf);
    book
      ..lastPage = 42
      ..pageCount = 300
      ..lastOpened = DateTime(2026, 12, 1)
      ..bookmarks.add(Bookmark(id: 'bm1', page: 10, label: 'Combat', created: DateTime(2026, 11, 1)));
    final zip = p.join(tmp.path, 'out', packageFileName('Home'));
    Directory(p.dirname(zip)).createSync();
    final r = await exportPackage([book], zip);
    expect(r, (books: 1, pdfs: 1, missing: 0));

    // A fresh device.
    resetLibrary();
    library.libraries
      ..clear()
      ..add(Library(id: 'other', name: 'home')); // same name, other id
    final imported = await importPackage(zip);
    expect(imported, (added: 1, updated: 0, missing: 0));
    final b = library.books.single;
    expect(library.isAppCopy(b), isTrue);
    expect(File(b.path).lengthSync(), 200000);
    expect(b.libraryId, 'other', reason: 'libraries match by name');
    expect(b.lastPage, 42);
    expect(b.bookmarks.single.label, 'Combat');
    expect(library.collections.single.name, 'Draw Steel');
    expect(b.collections, {library.collections.single.id});

    // Importing again merges: older progress loses, new bookmarks are added.
    b
      ..lastPage = 50
      ..lastOpened = DateTime(2026, 12, 5)
      ..bookmarks.clear();
    final again = await importPackage(zip);
    expect(again, (added: 0, updated: 1, missing: 0));
    expect(library.books, hasLength(1));
    expect(b.lastPage, 50);
    expect(b.bookmarks.single.id, 'bm1');
    expect(library.collections, hasLength(1));
  });

  test('a package without PDFs adds missing books that re-link later', () async {
    final book = (await library.importFile(pdfPath))!;
    final zip = p.join(tmp.path, 'data-only.zip');
    final r = await exportPackage([book], zip, includePdfs: false);
    expect(r.pdfs, 0);
    resetLibrary();
    library.canCheckFiles = true;
    final moved = p.join(tmp.path, 'moved', 'Rulebook.pdf');
    final imported = await importPackage(zip);
    expect(imported.added, 1);
    // The file shows up somewhere else: importing it re-links the entry.
    File(pdfPath).renameSync((File(moved)..parent.createSync()).path);
    library.refreshMissing();
    final relinked = await library.importFile(moved);
    expect(relinked, same(library.books.single));
    expect(library.books.single.missing, isFalse);
  });

  test('rejects files that are not packages', () async {
    final bad = File(p.join(tmp.path, 'bad.zip'))..writeAsStringSync('nope');
    expect(importPackage(bad.path), throwsA(isA<PackageException>()));
  });
}
