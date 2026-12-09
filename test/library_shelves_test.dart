import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_reader/library/library_screen.dart';
import 'package:pdf_reader/library_store.dart';
import 'package:pdf_reader/models.dart';
import 'package:pdf_reader/settings.dart';
import 'package:pdf_reader/storage.dart';

Book _book(String id, String title, {Set<String>? shelves, DateTime? added}) => Book(
  id: id,
  path: 'C:/nowhere/$title.pdf',
  title: title,
  fileSize: 1,
  fingerprint: '${id}0000000000',
  added: added ?? DateTime(2026, 1, 1),
  pageCount: 10,
  collections: shelves,
  libraryId: 'L1',
)..missing = true; // keeps thumbnails from trying to render a real file

void main() {
  setUp(() {
    appDataDir = Directory.systemTemp.createTempSync('shelves_test');
    library.books
      ..clear()
      ..addAll([
        _book('b0', 'Alpha', shelves: {'c1'}),
        _book('b1', 'Beta'),
        _book('b2', 'Gamma'),
        _book('b3', 'Delta'),
      ]);
    library.collections
      ..clear()
      ..addAll([
        Collection(id: 'c1', name: 'Novels', libraryId: 'L1'),
        Collection(id: 'c2', name: 'Uni', libraryId: 'L1'),
      ]);
    library.libraries
      ..clear()
      ..add(Library(id: 'L1', name: 'Home'));
    settings
      ..currentLibrary = 'L1'
      ..filterOrder = []
      ..libraryColumns = 0
      ..libraryGrid = true
      ..sort = 'title';
  });

  Future<void> pumpLibrary(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await tester.pump();
  }

  /// Long-presses [from] and drags it to [to].
  Future<void> dragHeld(WidgetTester tester, Offset from, Offset to, {int holdMs = 500}) async {
    final g = await tester.startGesture(from);
    await tester.pump(Duration(milliseconds: holdMs));
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 200));
    await g.up();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('bookshelves page lists shelves then loose books', (tester) async {
    await pumpLibrary(tester);
    expect(find.text('Bookshelves'), findsWidgets); // title + chip
    expect(find.text('1 book'), findsOneWidget); // Novels
    expect(find.text('0 books'), findsOneWidget); // Uni
    expect(find.text('Alpha'), findsNothing); // on a shelf, so not loose
    expect(find.text('Beta'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('dragging a book onto a shelf puts it there', (tester) async {
    await pumpLibrary(tester);
    final book = tester.getCenter(find.text('Gamma'));
    final shelf = tester.getCenter(find.text('1 book')) - const Offset(0, 120);
    await dragHeld(tester, book - const Offset(0, 100), shelf);
    expect(library.byId('b2')!.collections, contains('c1'));
    expect(find.textContaining('on “Novels”'), findsOneWidget); // snackbar
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('select books, then tap a shelf to put them on it', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pump();
    await tester.tap(find.text('Beta'));
    await tester.tap(find.text('Delta'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.text('0 books')); // the Uni shelf
    await tester.pump();
    expect(library.byId('b1')!.collections, contains('c2'));
    expect(library.byId('b3')!.collections, contains('c2'));
    expect(find.text('2 selected'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('filter chips: collections follow All by default and can be reordered', (tester) async {
    await pumpLibrary(tester);
    double x(String label) => tester.getCenter(find.widgetWithText(FilterChip, label)).dx;
    expect(x('Bookshelves') < x('All 4'), isTrue);
    expect(x('All 4') < x('Novels'), isTrue);
    expect(x('Uni') < x('Reading'), isTrue);

    // Move "Reading" to the front.
    await dragHeld(
      tester,
      tester.getCenter(find.widgetWithText(FilterChip, 'Reading')),
      tester.getTopLeft(find.widgetWithText(FilterChip, 'Bookshelves')) + const Offset(2, 10),
      holdMs: 800,
    );
    expect(settings.filterOrder.first, ':reading');
    expect(x('Reading') < x('Bookshelves'), isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Ctrl + scroll changes books per row', (tester) async {
    await pumpLibrary(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final at = tester.getCenter(find.text('Beta'));
    await tester.sendEventToBinding(PointerScrollEvent(position: at, scrollDelta: const Offset(0, -100)));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    // 1200 px wide fits 7 by default: one fewer now.
    expect(settings.libraryColumns, 6);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a shelf can be moved in among the books', (tester) async {
    await pumpLibrary(tester);
    // Page: Novels, Uni, Beta, Delta, Gamma. Drop Novels on Delta's right edge.
    final delta = tester.getRect(find.ancestor(of: find.text('Delta'), matching: find.byType(InkWell)).first);
    final novels = tester.getCenter(find.text('1 book')) - const Offset(0, 120);
    await dragHeld(tester, novels, Offset(delta.right - 4, delta.center.dy));
    expect(library.collectionById('c1')!.position, 3);
    expect(library.collectionById('c2')!.position, 0);
    expect(library.collections.map((c) => c.id), ['c2', 'c1']); // chips follow
    final x = tester.getCenter(find.text('1 book')).dx;
    expect(x > tester.getCenter(find.text('Delta')).dx, isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('pinching on empty space changes books per row', (tester) async {
    await pumpLibrary(tester);
    final a = await tester.startGesture(const Offset(500, 750));
    final b = await tester.startGesture(const Offset(700, 750));
    for (var i = 1; i <= 20; i++) {
      await a.moveTo(Offset(500 - 6.0 * i, 750));
      await b.moveTo(Offset(700 + 6.0 * i, 750));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pump();
    expect(settings.libraryColumns, inInclusiveRange(1, 5)); // was 7
    await tester.pump(const Duration(seconds: 5));
  });

  test('adding, deleting and filling shelves shifts everything together', () {
    String page() => library
        .shelfPage()
        .map((o) => o is Collection ? o.name : (o as Book).title)
        .join(', ');
    library.byId('b0')!.collections.clear(); // all four books loose
    library.collectionById('c1')!.position = 2;
    library.collectionById('c2')!.position = 3;
    expect(page(), 'Alpha, Beta, Novels, Uni, Delta, Gamma');

    final c = library.addCollection('New');
    expect(page(), 'New, Alpha, Beta, Novels, Uni, Delta, Gamma');

    library.keepShelfSlots(() => library.byId('b1')!.collections.add('c1')); // Beta onto Novels
    expect(page(), 'New, Alpha, Novels, Uni, Delta, Gamma');

    library.deleteCollection(c);
    expect(page(), 'Alpha, Novels, Uni, Delta, Gamma');
  });

  test('a new book never pushes a book past the shelves', () {
    String page() => library
        .shelfPage()
        .map((o) => o is Collection ? o.name : (o as Book).title)
        .join(', ');
    library.byId('b0')!.collections.clear();
    // Shelves at the end, after all the books.
    library.collectionById('c1')!.position = 4;
    library.collectionById('c2')!.position = 5;
    for (final sort in ['title', 'added', 'recent', 'custom']) {
      settings.sort = sort;
      library.keepShelfSlots(() {}); // settle positions for this order
      final before = page();
      final lastBook = before.split(', ').where((t) => t != 'Novels' && t != 'Uni').last;
      library.keepShelfSlots(() => library.books.add(_book('n$sort', 'Aardvark $sort', added: DateTime(2026, 6, 1))));
      final after = page().split(', ');
      expect(after.indexOf(lastBook), lessThan(after.indexOf('Novels')), reason: '$sort: $before -> $after');
      expect(after.sublist(after.length - 2), ['Novels', 'Uni'], reason: sort);
    }
  });

  test('a book taken off the page keeps the shelves after the same books', () {
    String page() => library
        .shelfPage()
        .map((o) => o is Collection ? o.name : (o as Book).title)
        .join(', ');
    library.byId('b0')!.collections.clear();
    library.collectionById('c1')!.position = 2;
    library.collectionById('c2')!.position = 3;
    expect(page(), 'Alpha, Beta, Novels, Uni, Delta, Gamma');
    library.keepShelfSlots(() => library.books.remove(library.byId('b0'))); // Alpha goes
    expect(page(), 'Beta, Novels, Uni, Delta, Gamma');
    library.keepShelfSlots(() => library.books.add(_book('b9', 'Epsilon'))); // after Delta
    expect(page(), 'Beta, Novels, Uni, Delta, Epsilon, Gamma');
  });

  testWidgets('searching the bookshelves page finds books on shelves, not shelves', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'alp'); // Alpha is on Novels
    await tester.pump();
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('1 book'), findsNothing); // no shelf tiles
    await tester.enterText(find.byType(TextField), 'novels'); // a shelf name: no books, no shelf
    await tester.pump();
    expect(find.text('1 book'), findsNothing);
    expect(find.text('Alpha'), findsNothing);
  });

  testWidgets('chip row scrolls with the mouse wheel and the arrow', (tester) async {
    await pumpLibrary(tester);
    final row = find.byType(ReorderableListView);
    double offset() => tester.state<ScrollableState>(find.descendant(of: row, matching: find.byType(Scrollable))).position.pixels;
    expect(find.byIcon(Icons.chevron_right), findsOneWidget); // chips overflow in the test font
    await tester.sendEventToBinding(
      PointerScrollEvent(position: tester.getCenter(find.widgetWithText(FilterChip, 'Novels')), scrollDelta: const Offset(0, 80)),
    );
    await tester.pump();
    expect(offset(), 80);
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    expect(offset(), greaterThan(80));
    expect(find.byIcon(Icons.chevron_left), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('libraries keep their own books and shelves', (tester) async {
    final work = library.addLibrary('Work');
    library.moveToLibrary([library.byId('b1')!], work.id); // Beta
    library.addCollection('Reports', libraryId: work.id);
    await pumpLibrary(tester);
    expect(find.text('Beta'), findsNothing);
    expect(find.text('Reports'), findsNothing);
    expect(find.text('Home'), findsWidgets); // title

    // Switch to Work through the title menu.
    await tester.tap(find.text('Home').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Work').last);
    await tester.pumpAndSettle();
    expect(settings.currentLibrary, work.id);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('Reports'), findsWidgets);
    expect(find.text('Novels'), findsNothing);

    // All libraries shows everything.
    await tester.tap(find.text('Work').first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('All libraries').last);
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('Gamma'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, 'Novels'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, 'Reports'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  test('a book put on a shelf of another library moves there', () {
    final work = library.addLibrary('Work');
    final reports = library.addCollection('Reports', libraryId: work.id);
    final alpha = library.byId('b0')!; // on Novels, in Home
    library.putOnShelf([alpha], reports);
    expect(alpha.libraryId, work.id);
    expect(alpha.collections, {reports.id}); // left the Home shelf
  });

  test('deleting a library moves its books and shelves', () {
    final work = library.addLibrary('Work');
    library.moveToLibrary([library.byId('b1')!], work.id);
    final reports = library.addCollection('Reports', libraryId: work.id);
    library.deleteLibrary(work, library.libraryById('L1')!);
    expect(library.libraries.map((l) => l.id), ['L1']);
    expect(library.byId('b1')!.libraryId, 'L1');
    expect(reports.libraryId, 'L1');
  });
}
