import 'dart:math';

String newId() {
  final r = Random();
  return DateTime.now().microsecondsSinceEpoch.toRadixString(36) + r.nextInt(1 << 30).toRadixString(36);
}

class Bookmark {
  Bookmark({required this.id, required this.page, required this.label, this.offset = 0, required this.created});

  final String id;

  /// 0-based page index.
  final int page;
  String label;

  /// Fraction (0..1) of the page that was scrolled past when the bookmark was set.
  final double offset;
  final DateTime created;

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'label': label,
    'offset': offset,
    'created': created.toIso8601String(),
  };

  factory Bookmark.fromJson(Map<String, dynamic> j) => Bookmark(
    id: j['id'] as String,
    page: j['page'] as int,
    label: j['label'] as String? ?? '',
    offset: (j['offset'] as num?)?.toDouble() ?? 0,
    created: DateTime.tryParse(j['created'] as String? ?? '') ?? DateTime.now(),
  );
}

/// A library entry. The library never copies PDFs: it only remembers where the
/// file lives ([path]) plus a content [fingerprint] used to find it again if it
/// is moved or renamed.
class Book {
  Book({
    required this.id,
    required this.path,
    required this.title,
    required this.fileSize,
    required this.fingerprint,
    required this.added,
    this.customTitle,
    this.lastOpened,
    this.lastPage = 0,
    this.pageOffset = 0,
    this.pageCount = 0,
    this.finished = false,
    this.position,
    this.coverPage = 0,
    this.coverImage,
    this.rotation = 0,
    this.sourcePath,
    this.libraryId = '',
    Set<String>? collections,
    List<Bookmark>? bookmarks,
  }) : collections = collections ?? {},
       bookmarks = bookmarks ?? [];

  final String id;
  String path;
  String title;
  String? customTitle;
  int fileSize;
  String fingerprint;
  final DateTime added;
  DateTime? lastOpened;

  /// 0-based page index of the reading position.
  int lastPage;

  /// Fraction of [lastPage] scrolled past at the top of the screen.
  double pageOffset;
  int pageCount;
  bool finished;
  final Set<String> collections;
  final List<Bookmark> bookmarks;

  /// Place in the user's own library order (null: not placed yet).
  int? position;

  /// Cover: 0-based page of the PDF, or an image file kept in the app's data
  /// folder ([coverImage], takes precedence).
  int coverPage;
  String? coverImage;

  /// Quarter turns clockwise the pages are shown at (0..3).
  int rotation;

  /// Where the PDF came from, if [path] is a copy kept in the app.
  String? sourcePath;

  /// The [Library] the book is in (each book is in exactly one).
  String libraryId;

  /// Runtime only: the file was not found at [path].
  bool missing = false;

  String get displayTitle => (customTitle != null && customTitle!.trim().isNotEmpty) ? customTitle! : title;

  double get progress {
    if (finished) return 1;
    if (pageCount <= 0) return 0;
    return ((lastPage + 1) / pageCount).clamp(0, 1).toDouble();
  }

  bool get started => lastOpened != null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'title': title,
    'customTitle': customTitle,
    'fileSize': fileSize,
    'fingerprint': fingerprint,
    'added': added.toIso8601String(),
    'lastOpened': lastOpened?.toIso8601String(),
    'lastPage': lastPage,
    'pageOffset': pageOffset,
    'pageCount': pageCount,
    'finished': finished,
    'collections': collections.toList(),
    'bookmarks': bookmarks.map((b) => b.toJson()).toList(),
    'position': position,
    'coverPage': coverPage,
    'rotation': rotation,
    'sourcePath': sourcePath,
    'coverImage': coverImage,
    'library': libraryId,
  };

  factory Book.fromJson(Map<String, dynamic> j) => Book(
    id: j['id'] as String,
    path: j['path'] as String,
    title: j['title'] as String? ?? '',
    customTitle: j['customTitle'] as String?,
    fileSize: j['fileSize'] as int? ?? 0,
    fingerprint: j['fingerprint'] as String? ?? '',
    added: DateTime.tryParse(j['added'] as String? ?? '') ?? DateTime.now(),
    lastOpened: DateTime.tryParse(j['lastOpened'] as String? ?? ''),
    lastPage: j['lastPage'] as int? ?? 0,
    pageOffset: (j['pageOffset'] as num?)?.toDouble() ?? 0,
    pageCount: j['pageCount'] as int? ?? 0,
    finished: j['finished'] as bool? ?? false,
    position: j['position'] as int?,
    coverPage: j['coverPage'] as int? ?? 0,
    rotation: (j['rotation'] as int? ?? 0) % 4,
    sourcePath: j['sourcePath'] as String?,
    coverImage: j['coverImage'] as String?,
    libraryId: j['library'] as String? ?? '',
    collections: ((j['collections'] as List?) ?? []).cast<String>().toSet(),
    bookmarks: ((j['bookmarks'] as List?) ?? [])
        .map((e) => Bookmark.fromJson((e as Map).cast<String, dynamic>()))
        .toList(),
  );
}

/// A collection of books, shown as a bookshelf on the Bookshelves page.
/// The order of [LibraryStore.collections] is the shelves' order.
class Collection {
  Collection({required this.id, required this.name, this.coverImage, this.position, this.libraryId = ''});
  final String id;
  String name;

  /// The [Library] the shelf is in; it only holds books of that library.
  String libraryId;

  /// Slot on the Bookshelves page, where shelves and loose books are mixed
  /// (null: not placed yet, shown before the books).
  int? position;

  /// Custom shelf cover (an image kept in the app's data folder); when null
  /// the shelf shows the covers of its first books.
  String? coverImage;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'coverImage': coverImage,
    'position': position,
    'library': libraryId,
  };
  factory Collection.fromJson(Map<String, dynamic> j) => Collection(
    id: j['id'] as String,
    name: j['name'] as String? ?? '',
    coverImage: j['coverImage'] as String?,
    position: j['position'] as int?,
    libraryId: j['library'] as String? ?? '',
  );
}

/// A separate library: its own books and bookshelves.
class Library {
  Library({required this.id, required this.name});
  final String id;
  String name;

  Map<String, dynamic> toJson() => {'id': id, 'name': name};
  factory Library.fromJson(Map<String, dynamic> j) =>
      Library(id: j['id'] as String, name: j['name'] as String? ?? 'Library');
}
