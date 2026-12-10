import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdf_reader/library_store.dart';
import 'package:pdf_reader/models.dart';
import 'package:pdf_reader/settings.dart';
import 'package:pdf_reader/storage.dart';

void main() {
  late Directory tmp;

  String write(String name, int seed) {
    final f = File(p.join(tmp.path, name))..createSync(recursive: true);
    f.writeAsBytesSync(List.generate(5000 + seed, (i) => (i * seed) % 251));
    return p.normalize(f.absolute.path);
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('versions_test');
    appDataDir = Directory(p.join(tmp.path, 'data'))..createSync();
    library.books.clear();
    library.collections.clear();
    library.ignored.clear();
    library.libraries
      ..clear()
      ..add(Library(id: 'L1', name: 'Home'));
    settings
      ..currentLibrary = 'L1'
      ..keepCopies = false;
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('a linked file changed in place is the same book, changed', () async {
    final path = write('Rules.pdf', 3);
    final book = (await library.importFile(path))!..lastPage = 7;
    expect((await library.findKnown(path))!.match, FileMatch.same);
    write('Rules.pdf', 5);
    final known = (await library.findKnown(path))!;
    expect(known.book, same(book));
    expect(known.match, FileMatch.changed);
    expect(await library.refreshFingerprint(book), isTrue);
    expect((await library.findKnown(path))!.match, FileMatch.same);
    expect(book.lastPage, 7);
    expect(library.books, hasLength(1));
  });

  test('a newer download updates the book and the old file stays out', () async {
    final old = write('lib/Rules.pdf', 3);
    final book = (await library.importFile(old))!..lastPage = 7;
    final newer = write('downloads/Rules (1).pdf', 5);
    final known = (await library.findKnown(newer))!;
    expect(known.match, FileMatch.sameName);
    expect(await library.updateFrom(book, newer), isTrue);
    expect(book.path, newer);
    expect(book.title, 'Rules');
    expect(book.lastPage, 7);
    // A folder scan does not bring the old version back.
    expect(await library.importFile(old, fromScan: true), isNull);
    // The next download is recognized too.
    expect((await library.findKnown(write('downloads/Rules (2).pdf', 9)))!.book, same(book));
    expect(library.books, hasLength(1));
  });

  test('unrelated names are not matched', () async {
    await library.importFile(write('Volume (1).pdf', 3));
    expect(await library.findKnown(write('Volume (2).pdf', 5)), isNull);
    expect(await library.findKnown(write('Other.pdf', 7)), isNull);
  });

  test('a copy kept in the app follows its original', () async {
    settings.keepCopies = true;
    final path = write('Rules.pdf', 3);
    final book = (await library.importFile(path))!;
    expect(book.sourcePath, path);
    write('Rules.pdf', 5);
    // Scans and imports never add the changed original as a second book.
    expect(await library.importFile(path, fromScan: true), same(book));
    expect((await library.findKnown(path))!.match, FileMatch.changed);
    expect(await library.updateFrom(book, path), isTrue);
    expect(library.isAppCopy(book), isTrue);
    expect(File(book.path).readAsBytesSync(), File(path).readAsBytesSync());
    expect((await library.findKnown(path))!.match, FileMatch.same);
  });

  test('opening a new file twice at once adds it once', () async {
    final path = write('New.pdf', 3);
    final r = await Future.wait([library.importFile(path), library.importFile(path)]);
    expect(r[0], same(r[1]));
    expect(library.books, hasLength(1));
  });
}
