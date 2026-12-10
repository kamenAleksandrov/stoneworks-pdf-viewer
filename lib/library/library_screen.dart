import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../file_access.dart';
import '../library_store.dart';
import '../models.dart';
import '../platform/external_open.dart';
import '../reader/reader_screen.dart';
import '../settings.dart';
import '../settings_screen.dart';
import '../tabs.dart';
import '../thumbnails.dart';
import 'file_drop.dart';
import 'library_search_screen.dart';
import '../widgets/horizontal_scroller.dart';
import '../widgets/package_actions.dart';
import 'reorder_grid.dart';

/// Filters: special ones are prefixed with ':', anything else is a collection id.
const _fShelves = ':shelves',
    _fAll = ':all',
    _fReading = ':reading',
    _fNew = ':new',
    _fDone = ':done',
    _fMissing = ':missing';

/// Where the built-in filters go when the user has not placed them; the
/// collections go right after [_fAll].
const _defaultFilterOrder = [_fShelves, _fAll, _fReading, _fNew, _fDone, _fMissing];

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String _filter = _fShelves;
  String _query = '';
  bool _searching = false;
  bool _busy = false;

  /// Multi-select: ids of the selected books.
  final _selected = <String>{};
  bool _selectMode = false;
  bool get _selecting => _selectMode || _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    libraryDropHandler = _onFileDrop;
  }

  @override
  void dispose() {
    if (libraryDropHandler == _onFileDrop) libraryDropHandler = null;
    super.dispose();
  }

  /// The collection being viewed, if any.
  Collection? get _shelf {
    if (_filter.startsWith(':')) return null;
    final c = library.collectionById(_filter);
    return c != null && library.shelfInView(c) ? c : null;
  }

  /// Books and shelves of the library on screen (or of all of them).
  Iterable<Book> get _books => library.books.where(library.bookInView);
  Iterable<Collection> get _shelves => library.collections.where(library.shelfInView);

  bool _matches(String text) => text.toLowerCase().contains(_query.trim().toLowerCase());

  /// Bookshelves page; while searching, the matching books instead,
  /// including those on shelves (so a book on a shelf can be found).
  List<Object> _shelfPageItems() {
    if (_query.trim().isNotEmpty) {
      return _sorted(_books.where((b) => _matches(b.displayTitle) || _matches(b.path)));
    }
    return library.shelfPage(libraryId: library.current?.id);
  }

  List<Book> _visible() {
    Iterable<Book> list = _books;
    switch (_filter) {
      case _fAll:
      case _fShelves:
        break;
      case _fReading:
        list = list.where((b) => b.started && !b.finished);
      case _fNew:
        list = list.where((b) => !b.started);
      case _fDone:
        list = list.where((b) => b.finished);
      case _fMissing:
        list = list.where((b) => b.missing);
      default:
        list = list.where((b) => b.collections.contains(_filter));
    }
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((b) => b.displayTitle.toLowerCase().contains(q) || b.path.toLowerCase().contains(q));
    }
    return _sorted(list);
  }

  List<Book> _sorted(Iterable<Book> list) => library.sorted(list);

  /// Applies a drag-and-drop result. [visible] is the new order of the books
  /// on screen (possibly a filtered subset): they are put back into the
  /// slots they occupied in the full list, and the library switches to
  /// "My order" starting from what was shown.
  void _reorder(List<Book> visible) {
    final all = _sorted(library.books);
    final ids = {for (final b in visible) b.id};
    var k = 0;
    for (var i = 0; i < all.length; i++) {
      if (ids.contains(all[i].id)) all[i] = visible[k++];
    }
    for (var i = 0; i < all.length; i++) {
      all[i].position = i;
    }
    if (settings.sort != 'custom') settings.update((s) => s.sort = 'custom');
    library.changed();
  }

  /// Bookshelves page drag result: each shelf keeps the slot it was put
  /// in; the loose books keep their order around them.
  void _reorderShelfPage(List<Object> order) {
    for (final (i, o) in order.indexed) {
      if (o is Collection) o.position = i;
    }
    _reorderShelves(order.whereType<Collection>().toList());
    final books = order.whereType<Book>().toList();
    final before = _sorted(_books.where((b) => b.collections.isEmpty)).map((b) => b.id).join();
    if (books.map((b) => b.id).join() != before) {
      _reorder(books);
    } else {
      library.changed();
    }
  }

  /// New shelf order; the collection chips follow it.
  void _reorderShelves(List<Collection> order) {
    library.reorderCollections(order);
    final ids = _filterIds();
    final slots = [
      for (var i = 0; i < ids.length; i++)
        if (!ids[i].startsWith(':')) i,
    ];
    for (var k = 0; k < slots.length && k < order.length; k++) {
      ids[slots[k]] = order[k].id;
    }
    _saveFilterOrder(ids);
  }

  /// Saves the chip order shown now, keeping other libraries' chips.
  void _saveFilterOrder(List<String> ids) {
    final others = [
      for (final id in settings.filterOrder)
        if (!id.startsWith(':') && !ids.contains(id)) id,
    ];
    settings.update((s) => s.filterOrder = [...ids, ...others]);
  }

  /// Every filter chip id in the user's order: built-ins first placed by
  /// [_defaultFilterOrder], new collections after the last known one.
  List<String> _filterIds() {
    final shelves = [for (final c in _shelves) c.id];
    final valid = {..._defaultFilterOrder, ...shelves};
    final out = [
      for (final id in settings.filterOrder)
        if (valid.contains(id)) id,
    ];
    for (final (i, id) in _defaultFilterOrder.indexed) {
      if (out.contains(id)) continue;
      // after the built-in that comes before it by default
      final prev = i == 0 ? -1 : out.indexOf(_defaultFilterOrder[i - 1]);
      out.insert(prev + 1, id);
    }
    for (final id in shelves) {
      if (out.contains(id)) continue;
      final lastShelf = out.lastIndexWhere((x) => !x.startsWith(':'));
      out.insert(lastShelf >= 0 ? lastShelf + 1 : out.indexOf(_fAll) + 1, id);
    }
    // Collection chips always follow the shelves' order.
    final slots = [
      for (var i = 0; i < out.length; i++)
        if (!out[i].startsWith(':')) i,
    ];
    for (var k = 0; k < slots.length; k++) {
      out[slots[k]] = shelves[k];
    }
    return out;
  }

  void _reorderFilters(List<String> ids) {
    _saveFilterOrder(ids);
    final shelves = [for (final id in ids) ?library.collectionById(id)];
    library.reorderCollections(shelves);
  }

  void _addToShelf(Iterable<Book> books, Collection shelf, {bool undo = true}) {
    final added = library.putOnShelf(books, shelf);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added.isEmpty
              ? 'Already on “${shelf.name}”'
              : added.length == 1
              ? 'Put “${added.first.displayTitle}” on “${shelf.name}”'
              : 'Put ${added.length} books on “${shelf.name}”',
        ),
        action: undo && added.isNotEmpty
            ? SnackBarAction(
                label: 'Undo',
                onPressed: () => library.keepShelfSlots(() {
                  for (final b in added) {
                    b.collections.remove(shelf.id);
                  }
                }),
              )
            : null,
      ),
    );
  }

  /// PC: PDFs (or folders) dropped from Explorer. Onto a bookshelf they go
  /// on that shelf; while viewing a collection they join it.
  Future<void> _onFileDrop(List<String> paths, Offset position) async {
    final areaId = _filter == _fShelves ? dropAreaAt(position) : null;
    final shelf = areaId != null ? library.collectionById(areaId) : _shelf;
    List<Book> books = [];
    await _run(() async {
      books = await library.importPaths(paths);
      _intoThisLibrary(books);
      return null;
    });
    if (!mounted) return;
    if (books.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No PDFs there')));
    } else if (shelf != null) {
      _addToShelf(books, shelf);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(books.length == 1 ? 'Added “${books.first.displayTitle}”' : 'Added ${books.length} PDFs'),
          action: books.length == 1 ? SnackBarAction(label: 'Open', onPressed: () => _openBook(books.first)) : null,
        ),
      );
    }
  }

  // ---- selection ----

  void _toggleSelected(Book b) => setState(() {
    if (!_selected.remove(b.id)) _selected.add(b.id);
    if (_selected.isEmpty) _selectMode = false;
  });

  void _endSelection() => setState(() {
    _selected.clear();
    _selectMode = false;
  });

  List<Book> get _selectedBooks => [for (final id in _selected) ?library.byId(id)];

  void _onBookTap(Book b) {
    final keys = HardwareKeyboard.instance;
    if (_selecting || keys.isControlPressed || keys.isShiftPressed) {
      _toggleSelected(b);
    } else {
      _openBook(b);
    }
  }

  Future<void> _removeSelected() async {
    final books = _selectedBooks;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${books.length} book${books.length == 1 ? '' : 's'}?'),
        content: Text(
          books.any(library.isAppCopy)
              ? 'They are removed from the library. Copies kept in the app are deleted; '
                    'your own PDF files are not.'
              : 'They are removed from the library only; the PDF files are not deleted.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    for (final b in books) {
      tabs.closeBook(b);
      library.remove(b);
    }
    _endSelection();
  }

  void _markSelectedFinished() {
    final books = _selectedBooks;
    final done = !books.every((b) => b.finished);
    for (final b in books) {
      b.finished = done;
    }
    library.changed();
    _endSelection();
  }

  void _removeSelectedFromShelf(Collection shelf) {
    library.keepShelfSlots(() {
      for (final b in _selectedBooks) {
        b.collections.remove(shelf.id);
      }
    });
    _endSelection();
  }

  Future<void> _newCollection({Iterable<Book> books = const []}) async {
    final name = await promptText(context, 'New bookshelf', '', hint: 'e.g. Uni, Novels, Work');
    if (name == null || name.trim().isEmpty) return;
    final c = library.addCollection(name.trim(), libraryId: books.firstOrNull?.libraryId);
    if (books.isNotEmpty) library.putOnShelf(books, c);
  }

  // ---- libraries ----

  void _switchLibrary(String id) {
    _endSelection();
    setState(() {
      _filter = _fShelves;
      _query = '';
      _searching = false;
    });
    library.showLibrary(id);
  }

  Future<void> _libraryMenuAction(String v) async {
    final current = library.current;
    switch (v) {
      case ':new':
        final name = await promptText(context, 'New library', '', hint: 'e.g. Work, Games, Uni');
        if (name == null || name.trim().isEmpty) return;
        _switchLibrary(library.addLibrary(name.trim()).id);
      case ':rename':
        if (current == null) return;
        final name = await promptText(context, 'Rename library', current.name);
        if (name == null || name.trim().isEmpty) return;
        current.name = name.trim();
        library.changed();
      case ':delete':
        if (current == null) return;
        await _deleteLibrary(current);
      default:
        _switchLibrary(v);
    }
  }

  Future<void> _deleteLibrary(Library lib) async {
    final others = library.libraries.where((l) => l != lib).toList();
    if (others.isEmpty) return;
    var target = others.first;
    final books = library.books.where((b) => b.libraryId == lib.id).length;
    final shelves = library.collections.where((c) => c.libraryId == lib.id).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Delete “${lib.name}”?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Its ${_bookCount(books)} and $shelves bookshel${shelves == 1 ? 'f' : 'ves'} move to:'),
              DropdownButton<Library>(
                value: target,
                isExpanded: true,
                items: [for (final l in others) DropdownMenuItem(value: l, child: Text(l.name))],
                onChanged: (l) => setState(() => target = l ?? target),
              ),
              const Text('No PDF files are deleted.'),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
          ],
        ),
      ),
    );
    if (ok == true) {
      library.deleteLibrary(lib, target);
      _switchLibrary(target.id);
    }
  }

  /// Asks which library to move [books] to.
  Future<void> _moveToLibrary(List<Book> books) async {
    final here = books.map((b) => b.libraryId).toSet();
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(books.length == 1 ? 'Move to library' : 'Move ${books.length} books to library'),
        children: [
          for (final l in library.libraries)
            SimpleDialogOption(
              onPressed: here.length == 1 && here.contains(l.id) ? null : () => Navigator.pop(context, l.id),
              child: Row(
                children: [
                  Icon(here.contains(l.id) ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 20),
                  const SizedBox(width: 12),
                  Expanded(child: Text(l.name)),
                ],
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, ':new'),
            child: const Row(children: [Icon(Icons.add, size: 20), SizedBox(width: 12), Text('New library…')]),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    var id = choice;
    if (choice == ':new') {
      final name = await promptText(context, 'New library', '', hint: 'e.g. Work, Games, Uni');
      if (name == null || name.trim().isEmpty) return;
      id = library.addLibrary(name.trim()).id;
    }
    library.moveToLibrary(books, id);
    _endSelection();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Moved ${_bookCount(books.length)} to “${library.libraryById(id)?.name}”'),
          action: SnackBarAction(label: 'Show', onPressed: () => _switchLibrary(id)),
        ),
      );
    }
  }

  /// Title: the library on screen, tap to switch / add / manage libraries.
  Widget _librarySwitcher(BuildContext context) {
    final current = library.current;
    final count = <String, int>{};
    for (final b in library.books) {
      count[b.libraryId] = (count[b.libraryId] ?? 0) + 1;
    }
    return PopupMenuButton<String>(
      tooltip: 'Switch library',
      onSelected: _libraryMenuAction,
      itemBuilder: (_) => [
        for (final l in library.libraries)
          CheckedPopupMenuItem(
            value: l.id,
            checked: current?.id == l.id,
            child: Text('${l.name}  ·  ${count[l.id] ?? 0}'),
          ),
        if (library.libraries.length > 1)
          CheckedPopupMenuItem(
            value: LibraryStore.allLibraries,
            checked: current == null,
            child: Text('All libraries  ·  ${library.books.length}'),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: ':new',
          child: ListTile(leading: Icon(Icons.add), title: Text('New library…')),
        ),
        if (current != null)
          PopupMenuItem(
            value: ':rename',
            child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text('Rename “${current.name}”…')),
          ),
        if (current != null && library.libraries.length > 1)
          PopupMenuItem(
            value: ':delete',
            child: ListTile(leading: const Icon(Icons.delete_outline), title: Text('Delete “${current.name}”…')),
          ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(current == null ? Icons.account_tree_outlined : Icons.local_library_outlined, size: 22),
          const SizedBox(width: 8),
          Flexible(child: Text(library.viewName, overflow: TextOverflow.ellipsis)),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
    );
  }

  Future<void> _run(Future<String?> Function() job) async {
    setState(() => _busy = true);
    try {
      final msg = await job();
      if (msg != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addFiles() async {
    final paths = await pickPdfFiles(context);
    if (paths.isEmpty) return;
    if (paths.length == 1) {
      // One file: open it, like double-clicking it would.
      final book = await openExternalPath(paths.single);
      if (book != null) _intoThisLibrary([book]);
      return;
    }
    await _run(() async {
      Book? last;
      final added = <Book>[];
      for (final path in paths) {
        last = await library.importFile(path) ?? last;
        if (last != null) added.add(last);
      }
      _intoThisLibrary(added);
      return 'Added ${paths.length} files';
    });
  }

  Future<void> _addFolder() async {
    final dir = await pickFolder(context, title: 'Add all PDFs in a folder');
    if (dir == null) return;
    await _run(() async {
      final books = await library.importPaths([dir]);
      _intoThisLibrary(books);
      return '${books.length} PDF${books.length == 1 ? '' : 's'} from that folder are in ${library.viewName}';
    });
  }

  /// Books the user added while looking at a library belong in it, even if
  /// they were already in another one.
  void _intoThisLibrary(List<Book> books) {
    final lib = library.current;
    if (lib != null) library.moveToLibrary(books, lib.id);
  }

  Future<void> _findMissing() async {
    final dir = await pickFolder(context, title: 'Search a folder for missing files');
    if (dir == null) return;
    await _run(() async {
      final before = library.missingCount;
      final files = await findPdfs(dir);
      // Only re-link: don't add every PDF in the folder.
      for (final f in files) {
        if (library.missingCount == 0) break;
        if (library.byPath(f) != null) continue;
        final fp = await fingerprintFile(f);
        if (fp == null) continue;
        final lost = library.books
            .where(
              (b) =>
                  b.missing &&
                  (b.fingerprint == fp.$1 || p.basename(b.path).toLowerCase() == p.basename(f).toLowerCase()),
            )
            .firstOrNull;
        if (lost != null) await library.relinkManually(lost, f, force: true);
      }
      library.refreshMissing();
      final found = before - library.missingCount;
      return found > 0 ? 'Found $found file${found == 1 ? '' : 's'}' : 'No missing files found there';
    });
  }

  Future<void> _openBook(Book book) async {
    if (!File(book.path).existsSync() && library.canCheckFiles) {
      book.missing = true;
      library.changed();
      await _missingDialog(book);
      return;
    }
    openBook(book);
  }

  Future<void> _missingDialog(Book book) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.link_off),
        title: const Text('File not found'),
        content: Text(
          '“${book.displayTitle}” is no longer at\n${prettyPath(book.path)}\n\n'
          'It may have been moved, renamed or deleted. Your progress and bookmarks are kept '
          'if you point the library to its new location.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'remove'), child: const Text('Remove')),
          TextButton(onPressed: () => Navigator.pop(context, 'folder'), child: const Text('Search folder')),
          FilledButton(onPressed: () => Navigator.pop(context, 'locate'), child: const Text('Locate file')),
        ],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'locate':
        await _locate(book);
      case 'folder':
        await _findMissing();
      case 'remove':
        tabs.closeBook(book);
        library.remove(book);
    }
  }

  Future<void> _locate(Book book) async {
    final path = await pickSinglePdf(context, startDir: p.dirname(book.path));
    if (path == null || !mounted) return;
    var ok = await library.relinkManually(book, path);
    if (!ok && mounted) {
      final force = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Different file?'),
          content: const Text(
            'This file\'s content does not match the one in your library (it may have been edited). '
            'Link it anyway? Progress and bookmarks will be kept.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Link anyway')),
          ],
        ),
      );
      if (force == true) ok = await library.relinkManually(book, path, force: true);
    }
    if (ok) {
      thumbnails.invalidate(book);
      library.changed();
    }
  }

  Future<void> _bookActions(Book book) async {
    final scheme = Theme.of(context).colorScheme;
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                title: Text(book.displayTitle, style: Theme.of(context).textTheme.titleMedium),
                subtitle: Text(prettyPath(book.path), style: TextStyle(color: book.missing ? scheme.error : null)),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.menu_book),
                title: const Text('Open'),
                onTap: () {
                  Navigator.pop(context);
                  _openBook(book);
                },
              ),
              ListTile(
                leading: const Icon(Icons.check_circle_outline),
                title: const Text('Select'),
                subtitle: const Text('To change several books at once'),
                onTap: () {
                  Navigator.pop(context);
                  setState(() => _selected.add(book.id));
                },
              ),
              if (library.libraries.length > 1)
                ListTile(
                  leading: const Icon(Icons.drive_file_move_outline),
                  title: const Text('Move to library…'),
                  subtitle: Text('Now in ${library.libraryById(book.libraryId)?.name ?? '?'}'),
                  onTap: () {
                    Navigator.pop(context);
                    _moveToLibrary([book]);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.collections_bookmark_outlined),
                title: const Text('Bookshelves…'),
                onTap: () {
                  Navigator.pop(context);
                  _editCollections([book]);
                },
              ),
              ListTile(
                leading: const Icon(Icons.ios_share),
                title: const Text('Export / share…'),
                onTap: () {
                  Navigator.pop(context);
                  exportPackageFlow(context, books: [book], name: book.displayTitle);
                },
              ),
              if (_shelf case final shelf? when book.collections.contains(shelf.id))
                ListTile(
                  leading: const Icon(Icons.playlist_remove),
                  title: Text('Remove from “${shelf.name}”'),
                  onTap: () {
                    Navigator.pop(context);
                    library.keepShelfSlots(() => book.collections.remove(shelf.id));
                  },
                ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Rename in library'),
                subtitle: const Text('The file itself is not renamed'),
                onTap: () async {
                  Navigator.pop(context);
                  final name = await promptText(this.context, 'Title', book.displayTitle);
                  if (name != null) {
                    book.customTitle = name.isEmpty || name == book.title ? null : name;
                    library.changed();
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: const Text('Change cover…'),
                onTap: () {
                  Navigator.pop(context);
                  _changeCover(book);
                },
              ),
              ListTile(
                leading: Icon(book.finished ? Icons.replay : Icons.done_all),
                title: Text(book.finished ? 'Mark as unfinished' : 'Mark as finished'),
                onTap: () {
                  book.finished = !book.finished;
                  library.changed();
                  Navigator.pop(context);
                },
              ),
              if (book.started)
                ListTile(
                  leading: const Icon(Icons.restart_alt),
                  title: const Text('Reset progress'),
                  onTap: () {
                    book
                      ..lastPage = 0
                      ..pageOffset = 0
                      ..finished = false
                      ..lastOpened = null;
                    library.changed();
                    Navigator.pop(context);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.find_in_page_outlined),
                title: const Text('Locate file…'),
                subtitle: const Text('If the file was moved or renamed'),
                onTap: () {
                  Navigator.pop(context);
                  _locate(book);
                },
              ),
              ListTile(
                leading: Icon(Icons.remove_circle_outline, color: scheme.error),
                title: Text('Remove from library', style: TextStyle(color: scheme.error)),
                subtitle: Text(
                  library.isAppCopy(book) ? 'The copy kept in the app is deleted' : 'The PDF file is not deleted',
                ),
                onTap: () {
                  Navigator.pop(context);
                  tabs.closeBook(book);
                  library.remove(book);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _changeCover(Book book) async {
    final custom = book.coverImage != null || book.coverPage != 0;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose an image…'),
              subtitle: const Text('A copy is kept with the library'),
              onTap: () => Navigator.pop(context, 'image'),
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Use a page of the PDF…'),
              onTap: () => Navigator.pop(context, 'page'),
            ),
            if (custom)
              ListTile(
                leading: const Icon(Icons.restore),
                title: const Text('Restore original cover'),
                onTap: () => Navigator.pop(context, 'reset'),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'image':
        final path = await pickImageFile();
        if (path == null) return;
        try {
          await thumbnails.setCoverImage(book, path);
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not use that image')));
          }
          return;
        }
      case 'page':
        final max = book.pageCount > 0 ? book.pageCount : null;
        final text = await promptText(
          context,
          'Cover page',
          '${book.coverPage + 1}',
          hint: max != null ? 'Page number (1–$max)' : 'Page number',
          number: true,
        );
        final n = int.tryParse(text ?? '');
        if (n == null || n < 1) return;
        thumbnails.setCoverPage(book, (max != null ? math.min(n, max) : n) - 1);
      case 'reset':
        thumbnails.setCoverPage(book, 0);
    }
    library.changed();
  }

  /// Puts [books] on / takes them off collections. A box is half-ticked
  /// when only some of the books are in that collection.
  Future<void> _editCollections(List<Book> books) async {
    if (books.isEmpty) return;
    bool? state(Collection c) {
      final n = books.where((b) => b.collections.contains(c.id)).length;
      return n == 0 ? false : (n == books.length ? true : null);
    }

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(books.length == 1 ? 'Bookshelves' : 'Bookshelves for ${books.length} books'),
          content: SizedBox(
            width: 340,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final c in library.collections.where(
                  (c) => library.shelfInView(c) || books.any((b) => b.libraryId == c.libraryId),
                ))
                  CheckboxListTile(
                    title: Text(c.name),
                    subtitle: library.libraries.length > 1 && library.showingAll
                        ? Text(library.libraryById(c.libraryId)?.name ?? '')
                        : null,
                    tristate: true,
                    value: state(c),
                    onChanged: (_) {
                      final add = state(c) != true;
                      setState(() {
                        if (add) {
                          library.putOnShelf(books, c);
                        } else {
                          library.keepShelfSlots(() {
                            for (final b in books) {
                              b.collections.remove(c.id);
                            }
                          });
                        }
                      });
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.add),
                  title: const Text('New bookshelf'),
                  onTap: () async {
                    final name = await promptText(context, 'New bookshelf', '', hint: 'e.g. Uni, Novels, Work');
                    if (name != null && name.trim().isNotEmpty) {
                      setState(() {
                        final c = library.addCollection(name.trim(), libraryId: books.first.libraryId);
                        library.putOnShelf(books, c);
                      });
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
        ),
      ),
    );
  }

  Future<void> _collectionMenu(Collection c) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(c.name, style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text(_bookCount(library.booksIn(c).length)),
            ),
            ListTile(
              leading: const Icon(Icons.shelves),
              title: const Text('Open'),
              onTap: () => Navigator.pop(context, 'open'),
            ),
            ListTile(
              leading: const Icon(Icons.edit),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('Choose a cover image…'),
              subtitle: const Text('A copy is kept with the library'),
              onTap: () => Navigator.pop(context, 'cover'),
            ),
            if (c.coverImage != null)
              ListTile(
                leading: const Icon(Icons.auto_awesome_mosaic_outlined),
                title: const Text('Show its books’ covers'),
                onTap: () => Navigator.pop(context, 'mosaic'),
              ),
            ListTile(
              leading: const Icon(Icons.ios_share),
              title: const Text('Export / share…'),
              subtitle: const Text('Its books with their reading data, as one file'),
              onTap: () => Navigator.pop(context, 'export'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete bookshelf'),
              subtitle: const Text('Books stay in your library'),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (v) {
      case 'open':
        _openShelf(c);
      case 'export':
        final books = library.booksIn(c).toList();
        if (books.isNotEmpty) await exportPackageFlow(context, books: books, name: c.name);
      case 'rename':
        final name = await promptText(context, 'Rename bookshelf', c.name);
        if (name != null && name.trim().isNotEmpty) {
          c.name = name.trim();
          library.changed();
        }
      case 'cover':
        final path = await pickImageFile();
        if (path == null) return;
        try {
          await thumbnails.setShelfCover(c, path);
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not use that image')));
          }
        }
        library.changed();
      case 'mosaic':
        await thumbnails.setShelfCover(c, null);
        library.changed();
      case 'delete':
        library.deleteCollection(c);
        if (_filter == c.id) setState(() => _filter = _fShelves);
    }
  }

  void _openShelf(Collection c) => setState(() {
    _filter = c.id;
    _query = '';
    _searching = false;
  });

  void _setColumns(int n) => settings.update((s) => s.libraryColumns = n.clamp(1, 12));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([library, settings]),
      builder: (context, _) {
        // The collection being viewed was deleted.
        if (!_filter.startsWith(':') && _shelf == null) _filter = _fShelves;
        _selected.removeWhere((id) => library.byId(id) == null);
        final scheme = Theme.of(context).colorScheme;
        final missing = _books.where((b) => b.missing).length;
        final shelfPage = _filter == _fShelves;
        return PopScope(
          canPop: !_selecting && shelfPage,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop || tabs.current != null) return; // a reader tab handles it
            if (_selecting) {
              _endSelection();
            } else {
              setState(() => _filter = _fShelves);
            }
          },
          child: Scaffold(
            // The on-screen keyboard (search) covers the books instead of
            // squeezing the page, which made them jump.
            resizeToAvoidBottomInset: false,
            appBar: _selecting ? _selectionBar(context) : _appBar(context),
            floatingActionButton: _selecting ? null : _AddButton(onFiles: _addFiles, onFolder: _addFolder),
            body: Column(
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (!library.canCheckFiles)
                  MaterialBanner(
                    content: const Text('Allow file access so the library can open your PDFs where they are.'),
                    leading: const Icon(Icons.folder_off_outlined),
                    actions: [
                      TextButton(
                        onPressed: () async {
                          if (await requestFileAccess()) {
                            library.canCheckFiles = true;
                            library.refreshMissing();
                          }
                        },
                        child: const Text('Allow'),
                      ),
                    ],
                  ),
                if (missing > 0 && _filter != _fMissing)
                  MaterialBanner(
                    backgroundColor: scheme.errorContainer,
                    content: Text(
                      '$missing file${missing == 1 ? ' was' : 's were'} moved or deleted.',
                      style: TextStyle(color: scheme.onErrorContainer),
                    ),
                    leading: Icon(Icons.link_off, color: scheme.onErrorContainer),
                    actions: [
                      TextButton(onPressed: () => setState(() => _filter = _fMissing), child: const Text('Show')),
                      TextButton(onPressed: _findMissing, child: const Text('Search folder')),
                    ],
                  ),
                _filters(context, missing),
                if (_selecting && shelfPage && _shelves.isNotEmpty)
                  _hint(context, Icons.touch_app_outlined, 'Tap a bookshelf to put the selected books on it.'),
                if (!_selecting && shelfPage && _shelves.isEmpty && _books.isNotEmpty)
                  _hint(
                    context,
                    Icons.shelves,
                    'Make a bookshelf with “+ Bookshelf”, then hold a book and drag it onto the shelf. Hold a shelf to move it.',
                  ),
                Expanded(child: _content(context)),
              ],
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _appBar(BuildContext context) {
    final shelf = _shelf;
    // Phones: fewer buttons, the rest in a menu, so the title has room.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return AppBar(
      leading: shelf != null
          ? IconButton(
              tooltip: 'Bookshelves',
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _filter = _fShelves),
            )
          : null,
      title: _searching
          ? TextField(
              autofocus: true,
              decoration: InputDecoration(
                hintText: _filter == _fShelves ? 'Search books' : 'Search ${library.viewName}',
                border: InputBorder.none,
              ),
              onChanged: (v) => setState(() => _query = v),
            )
          : shelf != null
          ? Text(shelf.name)
          : _librarySwitcher(context),
      actions: [
        IconButton(
          tooltip: 'Search',
          icon: Icon(_searching ? Icons.close : Icons.search),
          onPressed: () => setState(() {
            _searching = !_searching;
            _query = '';
          }),
        ),
        if (narrow) ...[
          _viewToggle(),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) => switch (v) {
              'inside' => _searchInside(),
              'sort' => _sortSheet(),
              'select' => setState(() => _selectMode = true),
              _ => _openSettings(),
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'inside',
                child: ListTile(leading: Icon(Icons.manage_search), title: Text('Search inside books')),
              ),
              PopupMenuItem(
                value: 'sort',
                child: ListTile(
                  leading: const Icon(Icons.sort),
                  title: const Text('Sort'),
                  subtitle: Text(_sortLabels[settings.sort] ?? ''),
                ),
              ),
              const PopupMenuItem(
                value: 'select',
                child: ListTile(leading: Icon(Icons.checklist), title: Text('Select books')),
              ),
              const PopupMenuItem(
                value: 'settings',
                child: ListTile(leading: Icon(Icons.settings_outlined), title: Text('Settings')),
              ),
            ],
          ),
        ] else ...[
          IconButton(
            tooltip: 'Search inside books',
            icon: const Icon(Icons.manage_search),
            onPressed: _searchInside,
          ),
          PopupMenuButton<String>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort),
            initialValue: settings.sort,
            onSelected: (v) => settings.update((s) => s.sort = v),
            itemBuilder: (_) => [
              for (final e in _sortLabels.entries) PopupMenuItem(value: e.key, child: Text(e.value)),
            ],
          ),
          _viewToggle(),
          IconButton(
            tooltip: 'Select books',
            icon: const Icon(Icons.checklist),
            onPressed: () => setState(() => _selectMode = true),
          ),
          IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: _openSettings),
        ],
      ],
    );
  }

  static const _sortLabels = {
    'custom': 'My order (hold a book to move it)',
    'recent': 'Recently read',
    'added': 'Recently added',
    'title': 'Title',
    'progress': 'Progress',
  };

  Widget _viewToggle() => IconButton(
    tooltip: settings.libraryGrid ? 'List view' : 'Covers view',
    icon: Icon(settings.libraryGrid ? Icons.view_list : Icons.grid_view),
    onPressed: () => settings.update((s) => s.libraryGrid = !s.libraryGrid),
  );

  void _searchInside() => LibrarySearchScreen.open(context, query: _searching ? _query : '');

  void _openSettings() => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));

  Future<void> _sortSheet() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Sort by')),
            for (final e in _sortLabels.entries)
              ListTile(
                leading: Icon(settings.sort == e.key ? Icons.check : null),
                title: Text(e.value),
                onTap: () => Navigator.pop(context, e.key),
              ),
          ],
        ),
      ),
    );
    if (v != null) settings.update((s) => s.sort = v);
  }

  /// Books on screen right now (what "Select all" selects).
  List<Book> _booksOnScreen() => _filter == _fShelves ? _shelfPageItems().whereType<Book>().toList() : _visible();

  PreferredSizeWidget _selectionBar(BuildContext context) {
    final shelf = _shelf;
    final books = _selectedBooks;
    final none = books.isEmpty;
    return AppBar(
      leading: IconButton(tooltip: 'Done', icon: const Icon(Icons.close), onPressed: _endSelection),
      title: Text(none ? 'Select books' : '${books.length} selected'),
      actions: [
        IconButton(
          tooltip: 'Select all',
          icon: const Icon(Icons.select_all),
          onPressed: () => setState(() => _selected.addAll(_booksOnScreen().map((b) => b.id))),
        ),
        IconButton(
          tooltip: 'Add to bookshelf…',
          icon: const Icon(Icons.library_add_outlined),
          onPressed: none ? null : () => _editCollections(books).then((_) => _endSelection()),
        ),
        IconButton(
          tooltip: 'Move to library…',
          icon: const Icon(Icons.drive_file_move_outline),
          onPressed: none ? null : () => _moveToLibrary(books),
        ),
        IconButton(
          tooltip: 'Export / share…',
          icon: const Icon(Icons.ios_share),
          onPressed: none
              ? null
              : () => exportPackageFlow(
                  context,
                  books: books,
                  name: books.length == 1 ? books.first.displayTitle : '${books.length} books',
                ).then((_) => _endSelection()),
        ),
        if (shelf != null)
          IconButton(
            tooltip: 'Remove from “${shelf.name}”',
            icon: const Icon(Icons.playlist_remove),
            onPressed: none ? null : () => _removeSelectedFromShelf(shelf),
          ),
        IconButton(
          tooltip: !none && books.every((b) => b.finished) ? 'Mark as unfinished' : 'Mark as finished',
          icon: const Icon(Icons.done_all),
          onPressed: none ? null : _markSelectedFinished,
        ),
        IconButton(
          tooltip: 'Remove from library',
          icon: const Icon(Icons.delete_outline),
          onPressed: none ? null : _removeSelected,
        ),
      ],
    );
  }

  Widget _hint(BuildContext context, IconData icon, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }

  Widget _bookCard(Book b) => _BookCard(
    book: b,
    onTap: () => _onBookTap(b),
    onMenu: () => _bookActions(b),
    selecting: _selecting,
    selected: _selected.contains(b.id),
  );

  Widget _bookTile(Book b) => _BookTile(
    book: b,
    onTap: () => _onBookTap(b),
    onMenu: () => _bookActions(b),
    selecting: _selecting,
    selected: _selected.contains(b.id),
  );

  void _onShelfTap(Collection c) {
    if (_selected.isNotEmpty) {
      _addToShelf(_selectedBooks, c);
      _endSelection();
    } else if (!_selecting) {
      _openShelf(c);
    }
  }

  Widget _shelfCard(Collection c, bool dropTarget) => FileDropArea(
    id: c.id,
    builder: (context, hovering) => _ShelfCard(
      shelf: c,
      books: _sorted(library.booksIn(c)),
      highlighted: dropTarget || hovering,
      onTap: () => _onShelfTap(c),
      onMenu: () => _collectionMenu(c),
    ),
  );

  static const _gridPadding = EdgeInsets.fromLTRB(12, 4, 12, 96);

  Widget _content(BuildContext context) {
    if (_books.isEmpty && _shelves.isEmpty) return _empty(context);
    final columns = settings.libraryColumns > 0 ? settings.libraryColumns : null;

    if (_filter == _fShelves) {
      final items = _shelfPageItems();
      if (items.isEmpty) return const Center(child: Text('Nothing here.'));
      if (!settings.libraryGrid) {
        return ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            for (final o in items)
              if (o is Collection)
                FileDropArea(
                  id: o.id,
                  builder: (context, hovering) => _ShelfTile(
                    shelf: o,
                    books: _sorted(library.booksIn(o)),
                    highlighted: hovering,
                    onTap: () => _onShelfTap(o),
                    onMenu: () => _collectionMenu(o),
                  ),
                )
              else
                _bookTile(o as Book),
          ],
        );
      }
      return ReorderGrid<Object>(
        padding: _gridPadding,
        items: items,
        idOf: (o) => o is Collection ? 'shelf:${o.id}' : (o as Book).id,
        canDropOnto: (dragged, target) => dragged is Book && target is Collection,
        onDropOnto: (dragged, target) => _addToShelf([dragged as Book], target as Collection),
        // All libraries: each library keeps its own order, so only dropping
        // books onto shelves works here.
        reorderEnabled: !library.showingAll,
        onReorder: _reorderShelfPage,
        columns: columns,
        onColumnsChanged: _setColumns,
        // While searching only some items show, so slots would not mean much.
        dragEnabled: !_selecting && _query.trim().isEmpty,
        itemBuilder: (context, o, dropTarget) => o is Collection ? _shelfCard(o, dropTarget) : _bookCard(o as Book),
      );
    }

    final books = _visible();
    if (books.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _shelf != null
                ? 'Nothing on this shelf yet. Drag books onto it on the Bookshelves page, '
                      'or select books and choose “Add to bookshelf”.'
                : 'Nothing here.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (settings.libraryGrid) {
      return ReorderGrid<Book>(
        padding: _gridPadding,
        items: books,
        idOf: (b) => b.id,
        onReorder: _reorder,
        columns: columns,
        onColumnsChanged: _setColumns,
        dragEnabled: !_selecting,
        itemBuilder: (context, b, _) => _bookCard(b),
      );
    }
    return ReorderableListView.builder(
      padding: const EdgeInsets.only(bottom: 96),
      buildDefaultDragHandles: false,
      itemCount: books.length,
      onReorder: (from, to) {
        final order = List.of(books);
        final b = order.removeAt(from);
        order.insert(to > from ? to - 1 : to, b);
        _reorder(order);
      },
      itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
        key: ValueKey(books[i].id),
        index: i,
        enabled: !_selecting,
        child: _bookTile(books[i]),
      ),
    );
  }

  /// Filter chips: hold one and drag to reorder. "+ Collection" stays put.
  Widget _filters(BuildContext context, int missing) {
    final all = _filterIds();
    final ids = [
      for (final id in all)
        if (id != _fMissing || missing > 0) id,
    ];
    String label(String id) => switch (id) {
      _fShelves => 'Bookshelves',
      _fAll => 'All ${_books.length}',
      _fReading => 'Reading',
      _fNew => 'Not started',
      _fDone => 'Finished',
      _fMissing => 'Missing $missing',
      _ => library.collectionById(id)?.name ?? '',
    };

    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: HorizontalScroller(
              builder: (context, controller) => ReorderableListView.builder(
                scrollController: controller,
                scrollDirection: Axis.horizontal,
                buildDefaultDragHandles: false,
                padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
                itemCount: ids.length,
                proxyDecorator: (child, _, _) => Material(type: MaterialType.transparency, child: child),
                onReorder: (from, to) {
                  final order = List.of(ids);
                  final id = order.removeAt(from);
                  order.insert(to > from ? to - 1 : to, id);
                  if (!order.contains(_fMissing)) {
                    order.insert(math.min(all.indexOf(_fMissing), order.length), _fMissing);
                  }
                  _reorderFilters(order);
                },
                itemBuilder: (context, i) {
                  final id = ids[i];
                  final shelf = id.startsWith(':') ? null : library.collectionById(id);
                  return ReorderableDelayedDragStartListener(
                    key: ValueKey(id),
                    index: i,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Center(
                        child: GestureDetector(
                          onSecondaryTap: shelf == null ? null : () => _collectionMenu(shelf),
                          child: FilterChip(
                            avatar: id == _fShelves ? const Icon(Icons.shelves, size: 18) : null,
                            label: Text(label(id)),
                            selected: _filter == id,
                            showCheckmark: false,
                            tooltip: shelf != null && _filter == id ? 'Tap again for options' : null,
                            onSelected: (_) {
                              if (shelf != null && _filter == id) {
                                _collectionMenu(shelf);
                              } else {
                                setState(() => _filter = id);
                              }
                            },
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12, left: 4),
            child: ActionChip(
              avatar: const Icon(Icons.add, size: 18),
              label: const Text('Bookshelf'),
              tooltip: 'New bookshelf',
              onPressed: () async {
                final before = library.collections.length;
                await _newCollection(books: _selectedBooks);
                if (library.collections.length > before && mounted) {
                  if (_selected.isNotEmpty) {
                    _endSelection();
                  } else if (_filter != _fShelves) {
                    setState(() => _filter = library.collections.last.id);
                  }
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.local_library_outlined, size: 72, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text(
            library.books.isEmpty ? 'Your library is empty' : '“${library.viewName}” is empty',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          const Text(
            'Add PDFs or a whole folder. Files stay where they are; the library only remembers where to find them.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: _addFiles,
                icon: const Icon(Icons.picture_as_pdf),
                label: const Text('Add PDFs'),
              ),
              OutlinedButton.icon(
                onPressed: _addFolder,
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Add folder'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _AddButton extends StatelessWidget {
  const _AddButton({required this.onFiles, required this.onFolder});
  final VoidCallback onFiles, onFolder;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.picture_as_pdf_outlined),
          onPressed: onFiles,
          child: const Text('Add PDFs'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.create_new_folder_outlined),
          onPressed: onFolder,
          child: const Text('Add folder'),
        ),
      ],
      builder: (context, ctrl, _) => FloatingActionButton.extended(
        onPressed: () => ctrl.isOpen ? ctrl.close() : ctrl.open(),
        icon: const Icon(Icons.add),
        label: const Text('Add'),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.book});
  final Book book;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(8),
      child: Icon(
        book.missing ? Icons.link_off : Icons.picture_as_pdf_outlined,
        color: scheme.onSurfaceVariant,
        size: 36,
      ),
    );
    return ValueListenableBuilder<File?>(
      valueListenable: thumbnails.of(book),
      builder: (context, file, _) =>
          file == null ? placeholder : Image.file(file, fit: BoxFit.cover, errorBuilder: (_, _, _) => placeholder),
    );
  }
}

String _progressLabel(Book b) {
  if (b.finished) return 'Finished';
  if (!b.started) return b.pageCount > 0 ? '${b.pageCount} pages · new' : 'New';
  if (b.pageCount == 0) return 'Opened';
  return 'p. ${b.lastPage + 1}/${b.pageCount} · ${(b.progress * 100).round()}%';
}

String _bookCount(int n) => '$n book${n == 1 ? '' : 's'}';

/// Tick shown on books while selecting.
class _SelectMark extends StatelessWidget {
  const _SelectMark({required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(color: scheme.surface.withValues(alpha: 0.8), shape: BoxShape.circle),
      child: Icon(
        selected ? Icons.check_circle : Icons.radio_button_unchecked,
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
        size: 26,
      ),
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({
    required this.book,
    required this.onTap,
    required this.onMenu,
    this.selecting = false,
    this.selected = false,
  });
  final Book book;
  final VoidCallback onTap, onMenu;
  final bool selecting, selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      onSecondaryTap: onMenu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Opacity(
                    opacity: book.missing ? 0.4 : (selecting && !selected ? 0.75 : 1),
                    child: _Cover(book: book),
                  ),
                ),
                if (selected)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.primary, width: 3),
                    ),
                  ),
                if (selecting) Positioned(left: 6, bottom: 6, child: _SelectMark(selected: selected)),
                if (book.missing)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Chip(
                      label: const Text('Missing'),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: scheme.errorContainer,
                      labelStyle: TextStyle(color: scheme.onErrorContainer, fontSize: 11),
                    ),
                  ),
                if (book.bookmarks.isNotEmpty)
                  Positioned(right: 6, top: 0, child: Icon(Icons.bookmark, color: scheme.primary)),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: IconButton(
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(backgroundColor: scheme.surface.withValues(alpha: 0.7)),
                    icon: const Icon(Icons.more_vert, size: 18),
                    onPressed: onMenu,
                  ),
                ),
              ],
            ),
          ),
          if (book.started && !book.finished)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(
                value: book.progress,
                minHeight: 3,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          const SizedBox(height: 4),
          Text(
            book.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          Text(
            _progressLabel(book),
            maxLines: 1,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _BookTile extends StatelessWidget {
  const _BookTile({
    required this.book,
    required this.onTap,
    required this.onMenu,
    this.selecting = false,
    this.selected = false,
  });
  final Book book;
  final VoidCallback onTap, onMenu;
  final bool selecting, selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final opened = book.lastOpened;
    return GestureDetector(
      onSecondaryTap: onMenu,
      child: ListTile(
        onTap: onTap,
        selected: selected,
        leading: SizedBox(
          width: 40,
          height: 56,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: _Cover(book: book),
              ),
              if (selecting) Center(child: _SelectMark(selected: selected)),
            ],
          ),
        ),
        title: Text(book.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              book.missing ? 'Missing · ${prettyPath(book.path)}' : prettyPath(p.dirname(book.path)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: book.missing ? scheme.error : null),
            ),
            Text(
              '${_progressLabel(book)}'
              '${opened != null ? ' · ${MaterialLocalizations.of(context).formatShortDate(opened)}' : ''}',
            ),
            if (book.started && !book.finished)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: LinearProgressIndicator(value: book.progress, minHeight: 2),
              ),
          ],
        ),
        isThreeLine: true,
        trailing: IconButton(icon: const Icon(Icons.more_vert), onPressed: onMenu),
      ),
    );
  }
}

/// A bookshelf's picture: its custom cover, or the covers of its first books.
class _ShelfCover extends StatelessWidget {
  const _ShelfCover({required this.shelf, required this.books});
  final Collection shelf;
  final List<Book> books;

  @override
  Widget build(BuildContext context) {
    final image = shelf.coverImage;
    if (image != null) {
      return Image.file(File(image), fit: BoxFit.cover, errorBuilder: (_, _, _) => _mosaic(context));
    }
    return _mosaic(context);
  }

  Widget _mosaic(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = books.take(4).toList();
    if (shown.isEmpty) {
      return Center(child: Icon(Icons.shelves, size: 40, color: scheme.onSurfaceVariant));
    }
    Widget slot(int i) => Expanded(
      child: i < shown.length
          ? ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: _Cover(book: shown[i]),
            )
          : const SizedBox.shrink(),
    );
    const gap = SizedBox(width: 4, height: 4);
    if (shown.length == 1) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: _Cover(book: shown[0]),
      );
    }
    if (shown.length == 2) {
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [slot(0), gap, slot(1)]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [slot(0), gap, slot(1)]),
        ),
        gap,
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [slot(2), gap, slot(3)]),
        ),
      ],
    );
  }
}

class _ShelfCard extends StatelessWidget {
  const _ShelfCard({
    required this.shelf,
    required this.books,
    required this.highlighted,
    required this.onTap,
    required this.onMenu,
  });
  final Collection shelf;
  final List<Book> books;

  /// A book or file is held over the shelf, ready to be dropped on it.
  final bool highlighted;
  final VoidCallback onTap, onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      onSecondaryTap: onMenu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: highlighted ? scheme.primaryContainer : scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: highlighted ? scheme.primary : scheme.outlineVariant,
                      width: highlighted ? 3 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: _ShelfCover(shelf: shelf, books: books),
                  ),
                ),
                if (highlighted) Center(child: Icon(Icons.add_circle, size: 48, color: scheme.primary)),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: IconButton(
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(backgroundColor: scheme.surface.withValues(alpha: 0.7)),
                    icon: const Icon(Icons.more_vert, size: 18),
                    onPressed: onMenu,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(Icons.shelves, size: 16, color: scheme.primary),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  shelf.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          Text(
            _bookCount(books.length),
            maxLines: 1,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _ShelfTile extends StatelessWidget {
  const _ShelfTile({
    required this.shelf,
    required this.books,
    required this.highlighted,
    required this.onTap,
    required this.onMenu,
  });
  final Collection shelf;
  final List<Book> books;
  final bool highlighted;
  final VoidCallback onTap, onMenu;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onSecondaryTap: onMenu,
      child: ListTile(
        onTap: onTap,
        selected: highlighted,
        leading: SizedBox(
          width: 48,
          height: 56,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: _ShelfCover(shelf: shelf, books: books),
          ),
        ),
        title: Text(shelf.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(_bookCount(books.length)),
        trailing: IconButton(icon: const Icon(Icons.more_vert), onPressed: onMenu),
      ),
    );
  }
}
