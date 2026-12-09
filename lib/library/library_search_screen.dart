import 'dart:io';

import 'package:flutter/material.dart';

import '../library_search.dart';
import '../library_store.dart';
import '../models.dart';
import '../tabs.dart';
import '../thumbnails.dart';

/// Searches the text of every book in the library (see [LibrarySearch]).
/// The results stay in [librarySearch], so coming back shows them again.
class LibrarySearchScreen extends StatefulWidget {
  const LibrarySearchScreen({super.key, this.initialQuery = ''});
  final String initialQuery;

  static Future<void> open(BuildContext context, {String query = ''}) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => LibrarySearchScreen(initialQuery: query)));

  @override
  State<LibrarySearchScreen> createState() => _LibrarySearchScreenState();
}

class _LibrarySearchScreenState extends State<LibrarySearchScreen> {
  final s = librarySearch;
  late final _text = TextEditingController(
    text: widget.initialQuery.trim().isNotEmpty ? widget.initialQuery.trim() : s.query,
  );
  final _focus = FocusNode();

  /// Books whose results are all shown (otherwise only the first few).
  final _expanded = <String>{};

  /// Search every library, not just the one on screen.
  bool _allLibraries = library.current == null;

  /// Leaving to open a result keeps a running search going.
  bool _openingResult = false;

  static const _collapsedHits = 3;

  @override
  void initState() {
    super.initState();
    s.addListener(_changed);
    s.prune();
    final q = LibrarySearch.normalizeQuery(widget.initialQuery);
    if (q.length >= LibrarySearch.minQueryLength && q != s.query) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    } else if (s.query.isEmpty) {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    s.removeListener(_changed);
    // Don't keep reading PDFs in the background once the screen is closed.
    if (!_openingResult) s.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<Book> get _scope => _allLibraries ? library.books.toList() : library.books.where(library.bookInView).toList();

  Future<void> _start() async {
    final q = LibrarySearch.normalizeQuery(_text.text);
    if (q.length < LibrarySearch.minQueryLength) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Type at least ${LibrarySearch.minQueryLength} characters.')),
      );
      return;
    }
    final plan = s.plan(_scope);
    var indexNew = true;
    if (plan.isBig) {
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Read the books first?'),
          content: Text(
            '${plan.toIndex.length} book${plan.toIndex.length == 1 ? '' : 's'} '
            '(about ${plan.pagesToIndex} pages) have not been searched before. Their text has to be read '
            'once, which can take a few minutes; it is saved, so later searches are quick.\n\n'
            '${plan.ready.length} book${plan.ready.length == 1 ? ' is' : 's are'} ready to search now. '
            'You can stop at any time; books already read stay ready.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            if (plan.ready.isNotEmpty)
              TextButton(onPressed: () => Navigator.pop(context, 'ready'), child: const Text('Only ready books')),
            FilledButton(onPressed: () => Navigator.pop(context, 'all'), child: const Text('Read and search')),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      indexNew = choice == 'all';
    }
    _expanded.clear();
    s.run(q, plan, indexNew: indexNew);
  }

  void _openHit(BookHits r, LibraryHit h) {
    _openingResult = true;
    Navigator.pop(context);
    tabs.openAtSearchHit(r.book, s.query, h.page, h.nth);
  }

  @override
  Widget build(BuildContext context) {
    final multi = library.libraries.length > 1;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _text,
          focusNode: _focus,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(hintText: 'Search inside all books', border: InputBorder.none),
          onSubmitted: (_) => _start(),
        ),
        actions: [
          if (s.running)
            IconButton(tooltip: 'Stop', icon: const Icon(Icons.stop_circle_outlined), onPressed: s.cancel)
          else
            IconButton(tooltip: 'Search', icon: const Icon(Icons.search), onPressed: _start),
          if (_text.text.isNotEmpty || s.query.isNotEmpty)
            IconButton(
              tooltip: 'Clear',
              icon: const Icon(Icons.clear),
              onPressed: () {
                _text.clear();
                s.clear();
                _focus.requestFocus();
              },
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (multi && library.current != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(library.current!.name),
                        selected: !_allLibraries,
                        onSelected: (_) => setState(() => _allLibraries = false),
                      ),
                      ChoiceChip(
                        label: const Text('All libraries'),
                        selected: _allLibraries,
                        onSelected: (_) => setState(() => _allLibraries = true),
                      ),
                    ],
                  ),
                ),
              _status(context),
              Expanded(child: _results(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _status(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    if (s.query.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          'Finds a word or phrase in the text of every book. The first search reads each book once '
          '(that can take a while for a big library); after that, searches are quick.',
          style: style,
        ),
      );
    }
    final String line;
    double? progress;
    if (s.running) {
      final b = s.indexing;
      if (b != null) {
        line =
            'Reading “${b.displayTitle}” for the first time'
            '${s.indexingPages > 0 ? ' · page ${s.indexingPage}/${s.indexingPages}' : ''}'
            ' · book ${s.booksSearched + 1} of ${s.booksTotal}';
        progress = s.indexingPages > 0 ? s.indexingPage / s.indexingPages : null;
      } else {
        line = 'Searching… ${s.booksSearched}/${s.booksTotal} books';
        progress = s.booksTotal > 0 ? s.booksSearched / s.booksTotal : null;
      }
    } else {
      final n = s.results.fold<int>(0, (a, r) => a + r.count);
      line = n == 0
          ? 'No matches for “${s.query}”'
          : '$n match${n == 1 ? '' : 'es'} in ${s.results.length} book${s.results.length == 1 ? '' : 's'}'
                '${s.truncated ? ' (stopped at ${LibrarySearch.maxHitsTotal} results; try a longer phrase)' : ''}';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(line, style: style),
          if (s.running) ...[const SizedBox(height: 6), LinearProgressIndicator(value: progress)],
        ],
      ),
    );
  }

  Widget _results(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = <Widget>[];
    for (final r in s.results) {
      final all = _expanded.contains(r.book.id);
      final shown = all ? r.hits : r.hits.take(_collapsedHits);
      rows.add(
        ListTile(
          leading: _Cover(book: r.book),
          title: Text(r.book.displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text('${r.count} match${r.count == 1 ? '' : 'es'}'),
          onTap: () => _openHit(r, r.hits.first),
        ),
      );
      for (final h in shown) {
        rows.add(
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 72, right: 16),
            leading: SizedBox(
              width: 44,
              child: Text('p${h.page + 1}', style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
            title: _snippet(h, scheme),
            onTap: () => _openHit(r, h),
          ),
        );
      }
      if (r.count > _collapsedHits) {
        final more = all
            ? (r.count > r.hits.length ? '${r.count - r.hits.length} more not listed: open the book to see them' : null)
            : 'Show all ${r.count}';
        if (more != null) {
          rows.add(
            Padding(
              padding: const EdgeInsets.only(left: 64),
              child: Align(
                alignment: Alignment.centerLeft,
                child: all
                    ? Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(more, style: Theme.of(context).textTheme.bodySmall),
                      )
                    : TextButton(onPressed: () => setState(() => _expanded.add(r.book.id)), child: Text(more)),
              ),
            ),
          );
        }
      }
      rows.add(const Divider(height: 1));
    }
    if (s.skipped.isNotEmpty && !s.running) {
      rows.add(
        ExpansionTile(
          leading: const Icon(Icons.info_outline),
          title: Text('${s.skipped.length} book${s.skipped.length == 1 ? '' : 's'} not searched'),
          children: [
            for (final e in s.skipped.entries)
              ListTile(dense: true, title: Text(e.key.displayTitle), subtitle: Text(e.value)),
          ],
        ),
      );
    }
    return ListView(children: rows);
  }

  Widget _snippet(LibraryHit h, ColorScheme scheme) {
    final t = h.snippet;
    final a = h.matchStart.clamp(0, t.length);
    final b = (h.matchStart + h.matchLength).clamp(a, t.length);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: a > 0 ? '…${t.substring(0, a)}' : ''),
          TextSpan(
            text: t.substring(a, b),
            style: TextStyle(backgroundColor: scheme.tertiaryContainer, fontWeight: FontWeight.bold),
          ),
          TextSpan(text: '${t.substring(b)}…'),
        ],
      ),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.book});
  final Book book;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 40,
      height: 52,
      child: ValueListenableBuilder<File?>(
        valueListenable: thumbnails.of(book),
        builder: (context, f, _) => f == null
            ? const Icon(Icons.picture_as_pdf_outlined)
            : ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: Image.file(f, fit: BoxFit.cover),
              ),
      ),
    );
  }
}
