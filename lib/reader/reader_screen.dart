import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../library/library_search_screen.dart';
import '../library_store.dart';
import '../models.dart';
import '../settings.dart';
import '../tabs.dart';
import '../widgets/display_settings.dart';
import 'pdf_view.dart';
import 'reader_controller.dart';

/// Hides toolbars and the tab strip for distraction-free reading.
final immersive = ValueNotifier<bool>(false);

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({super.key, required this.controller});
  final ReaderController controller;

  @override
  State<ReaderScreen> createState() => ReaderScreenState();
}

class ReaderScreenState extends State<ReaderScreen> with SingleTickerProviderStateMixin {
  ReaderController get c => widget.controller;
  final _scaffold = GlobalKey<ScaffoldState>();
  final viewFocus = FocusNode(debugLabel: 'pdf view');
  final _searchFocus = FocusNode();
  final _searchText = TextEditingController();
  late final _panelTabs = TabController(length: 3, vsync: this);
  bool _panelOpen = false; // docked panel on wide screens
  double? _sliderValue;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    _panelTabs.addListener(() {
      if (_panelTabs.index == 2 && !_panelTabs.indexIsChanging) _searchFocus.requestFocus();
    });
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    c.removeListener(_changed);
    viewFocus.dispose();
    _searchFocus.dispose();
    _searchText.dispose();
    _panelTabs.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // A search started from elsewhere (the library-wide search): show it.
    if (!_searchFocus.hasFocus && c.query.isNotEmpty && _searchText.text.trim() != c.query) {
      _searchText.text = c.query;
    }
    setState(() {});
  }

  /// Keyboard shortcuts are handled globally (not through focus) so they keep
  /// working after dialogs or sheets close. Only the active tab responds, only
  /// when no dialog is open, and plain keys are ignored while typing.
  bool _onKey(KeyEvent e) {
    if (e is KeyUpEvent || !mounted || tabs.current != c) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final keyboard = HardwareKeyboard.instance;
    for (final entry in _globalKeys.entries) {
      if (entry.key.accepts(e, keyboard)) {
        entry.value();
        return true;
      }
    }
    if (_isTyping()) return false;
    for (final entry in _viewKeys.entries) {
      if (entry.key.accepts(e, keyboard)) {
        entry.value();
        return true;
      }
    }
    return false;
  }

  static bool _isTyping() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool get _wide => MediaQuery.sizeOf(context).width >= 900;

  void openPanel(int tab) {
    _panelTabs.index = tab;
    if (_wide) {
      setState(() => _panelOpen = true);
    } else {
      _scaffold.currentState?.openDrawer();
    }
    if (tab == 2) {
      Future.delayed(const Duration(milliseconds: 250), () {
        _searchFocus.requestFocus();
        _searchText.selection = TextSelection(baseOffset: 0, extentOffset: _searchText.text.length);
      });
    }
  }

  void _closePanelIfNarrow() {
    if (!_wide) _scaffold.currentState?.closeDrawer();
  }

  Future<void> _goToPageDialog() async {
    final text = '${c.currentPage + 1}';
    final ctrl = TextEditingController(text: text)..selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    final page = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Go to page'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(helperText: '1 – ${c.pageCount}'),
          onSubmitted: (v) => Navigator.pop(context, int.tryParse(v)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, int.tryParse(ctrl.text)), child: const Text('Go')),
        ],
      ),
    );
    if (page != null) c.goToPage(page - 1);
  }

  void _toggleTwoPages() => settings.update((s) => s.twoPages = !s.twoPages);

  Map<ShortcutActivator, VoidCallback> get _globalKeys => {
    const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => openPanel(2),
    const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): c.goBack,
    const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): c.goForward,
    const SingleActivator(LogicalKeyboardKey.keyB, control: true): c.toggleBookmark,
    const SingleActivator(LogicalKeyboardKey.keyD, control: true): c.toggleBookmark,
    const SingleActivator(LogicalKeyboardKey.keyG, control: true): _goToPageDialog,
    const SingleActivator(LogicalKeyboardKey.equal, control: true): () => c.zoomBy(1.2),
    const SingleActivator(LogicalKeyboardKey.add, control: true): () => c.zoomBy(1.2),
    const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true): () => c.zoomBy(1.2),
    const SingleActivator(LogicalKeyboardKey.minus, control: true): () => c.zoomBy(1 / 1.2),
    const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true): () => c.zoomBy(1 / 1.2),
    const SingleActivator(LogicalKeyboardKey.digit0, control: true): () => c.setFit(FitMode.page),
    const SingleActivator(LogicalKeyboardKey.digit2, control: true): () => c.setFit(FitMode.width),
    const SingleActivator(LogicalKeyboardKey.keyT, control: true): _toggleTwoPages,
    const SingleActivator(LogicalKeyboardKey.keyR, control: true): () => c.rotate(1),
    const SingleActivator(LogicalKeyboardKey.keyR, control: true, shift: true): () => c.rotate(-1),
    const SingleActivator(LogicalKeyboardKey.f3): c.nextHit,
    const SingleActivator(LogicalKeyboardKey.f3, shift: true): c.prevHit,
  };

  Map<ShortcutActivator, VoidCallback> get _viewKeys => {
    const SingleActivator(LogicalKeyboardKey.pageDown): () => c.scrollScreen(0.9),
    const SingleActivator(LogicalKeyboardKey.space): () => c.scrollScreen(0.9),
    const SingleActivator(LogicalKeyboardKey.pageUp): () => c.scrollScreen(-0.9),
    const SingleActivator(LogicalKeyboardKey.space, shift: true): () => c.scrollScreen(-0.9),
    const SingleActivator(LogicalKeyboardKey.arrowDown): () => c.scrollScreen(0.12),
    const SingleActivator(LogicalKeyboardKey.arrowUp): () => c.scrollScreen(-0.12),
    const SingleActivator(LogicalKeyboardKey.arrowRight): () => c.sideways(0.15),
    const SingleActivator(LogicalKeyboardKey.arrowLeft): () => c.sideways(-0.15),
    const SingleActivator(LogicalKeyboardKey.backspace): c.goBack,
    const SingleActivator(LogicalKeyboardKey.backspace, shift: true): c.goForward,
    const SingleActivator(LogicalKeyboardKey.home): () => c.goToPage(0),
    const SingleActivator(LogicalKeyboardKey.end): () => c.goToPage(c.pageCount - 1),
    const SingleActivator(LogicalKeyboardKey.keyC, control: true): c.copySelection,
    const SingleActivator(LogicalKeyboardKey.escape): () {
      if (!c.selection.isEmpty) {
        c.selection.clear();
      } else if (c.query.isNotEmpty) {
        _searchText.clear();
        c.clearSearch();
      } else if (immersive.value) {
        immersive.value = false;
      }
    },
  };

  @override
  Widget build(BuildContext context) {
    final panel = _SidePanel(
      controller: c,
      tabs: _panelTabs,
      searchText: _searchText,
      searchFocus: _searchFocus,
      onNavigate: _closePanelIfNarrow,
      onClose: _wide ? () => setState(() => _panelOpen = false) : null,
    );

    return Scaffold(
      key: _scaffold,
      drawer: _wide ? null : Drawer(width: 340, child: SafeArea(child: panel)),
      body: ValueListenableBuilder<bool>(
        valueListenable: immersive,
        builder: (context, hideUi, _) => Column(
          children: [
            if (!hideUi) _toolbar(context),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_wide && _panelOpen) ...[SizedBox(width: 320, child: panel), const VerticalDivider(width: 1)],
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: Focus(
                            focusNode: viewFocus,
                            autofocus: true,
                            child: GestureDetector(
                              onTapDown: (_) => viewFocus.requestFocus(),
                              behavior: HitTestBehavior.translucent,
                              child: PdfView(controller: c, onToggleUi: () => immersive.value = !immersive.value),
                            ),
                          ),
                        ),
                        // Full screen hides the bars: keep the page number.
                        if (hideUi && c.pageCount > 0)
                          Positioned(
                            right: 16,
                            bottom: 12,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: const Color(0x99000000),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                  child: Text(
                                    '${c.pageLabel(c.currentPage)} / ${c.pageCount}',
                                    style: const TextStyle(color: Colors.white, fontSize: 12),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (c.query.isNotEmpty) Positioned(bottom: 12, left: 0, right: 0, child: _searchPill()),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ListenableBuilder(
              listenable: settings,
              builder: (context, _) => !hideUi && c.pageCount > 0 && settings.showProgressBar
                  ? _bottomBar(context)
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chapter = c.chapterIndexFor(c.currentPage);
    final bookmarked = c.currentBookmark != null;
    final wide = _wide;
    // Phones: the tab already shows the book's title, so the toolbar shows
    // where you are instead, and rarer buttons move to the ⋮ menu.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Material(
      color: scheme.surfaceContainer,
      child: SafeArea(
        bottom: false,
        top: tabs.tabs.isEmpty,
        child: SizedBox(
          height: 52,
          child: IconButtonTheme(
            data: IconButtonThemeData(
              style: IconButton.styleFrom(visualDensity: narrow ? VisualDensity.compact : null),
            ),
            child: Row(
            children: [
              IconButton(
                tooltip: 'Contents & bookmarks',
                icon: const Icon(Icons.menu_book_outlined),
                onPressed: () {
                  if (wide && _panelOpen && _panelTabs.index != 2) {
                    setState(() => _panelOpen = false);
                  } else {
                    openPanel(0);
                  }
                },
              ),
              IconButton(
                tooltip: 'Back (Alt+←)',
                icon: const Icon(Icons.arrow_back),
                onPressed: c.canGoBack ? c.goBack : null,
              ),
              IconButton(
                tooltip: 'Forward (Alt+→)',
                icon: const Icon(Icons.arrow_forward),
                onPressed: c.canGoForward ? c.goForward : null,
              ),
              const SizedBox(width: 4),
              Expanded(child: _titleBlock(context, chapter, narrow)),
              // On phones the page number is in the title.
              if (!narrow && c.pageCount > 0)
                Tooltip(
                  message: 'Go to page (Ctrl+G)',
                  child: TextButton(
                    onPressed: _goToPageDialog,
                    child: Text('${c.pageLabel(c.currentPage)} / ${c.pageCount}'),
                  ),
                ),
              if (wide) ...[
                IconButton(
                  tooltip: 'Zoom out (Ctrl −)',
                  icon: const Icon(Icons.zoom_out),
                  onPressed: () => c.zoomBy(1 / 1.2),
                ),
                TextButton(onPressed: () => c.setFit(FitMode.width), child: Text('${(c.zoom * 100).round()}%')),
                IconButton(
                  tooltip: 'Zoom in (Ctrl +)',
                  icon: const Icon(Icons.zoom_in),
                  onPressed: () => c.zoomBy(1.2),
                ),
              ],
              if (!narrow)
              IconButton(
                tooltip: c.fit == FitMode.page ? 'Fit width (Ctrl+2)' : 'Fit whole page (Ctrl+0)',
                icon: Icon(c.fit == FitMode.page ? Icons.width_full_outlined : Icons.fit_screen_outlined),
                onPressed: () => c.setFit(c.fit == FitMode.page ? FitMode.width : FitMode.page),
              ),
              if (!narrow) ...[
                IconButton(
                  tooltip: settings.twoPages ? 'One page (Ctrl+T)' : 'Two pages side by side (Ctrl+T)',
                  icon: Icon(settings.twoPages ? Icons.insert_drive_file_outlined : Icons.auto_stories_outlined),
                  onPressed: _toggleTwoPages,
                ),
                IconButton(
                  tooltip: 'Rotate right (Ctrl+R)',
                  icon: const Icon(Icons.rotate_90_degrees_cw_outlined),
                  onPressed: () => c.rotate(1),
                ),
              ],
              IconButton(tooltip: 'Search (Ctrl+F)', icon: const Icon(Icons.search), onPressed: () => openPanel(2)),
              IconButton(
                tooltip: bookmarked ? 'Remove bookmark (Ctrl+B)' : 'Bookmark this page (Ctrl+B)',
                icon: Icon(bookmarked ? Icons.bookmark : Icons.bookmark_border),
                color: bookmarked ? scheme.primary : null,
                onPressed: c.toggleBookmark,
              ),
              if (!narrow)
              IconButton(
                tooltip: 'Page colors & cropping',
                icon: const Icon(Icons.format_color_fill),
                onPressed: () => showDisplaySettings(context),
              ),
              PopupMenuButton<String>(
                tooltip: 'More',
                onSelected: (v) {
                  switch (v) {
                    case 'goto':
                      _goToPageDialog();
                    case 'colors':
                      showDisplaySettings(context);
                    case 'zin':
                      c.zoomBy(1.2);
                    case 'zout':
                      c.zoomBy(1 / 1.2);
                    case 'fit':
                      c.setFit(FitMode.width);
                    case 'fitpage':
                      c.setFit(FitMode.page);
                    case 'two':
                      _toggleTwoPages();
                    case 'cw':
                      c.rotate(1);
                    case 'ccw':
                      c.rotate(-1);
                    case 'bookmarks':
                      openPanel(1);
                    case 'progress':
                      settings.update((s) => s.showProgressBar = !s.showProgressBar);
                    case 'full':
                      immersive.value = true;
                    case 'close':
                      tabs.closeBook(c.book);
                  }
                },
                itemBuilder: (_) => [
                  if (narrow)
                    PopupMenuItem(
                      value: 'colors',
                      child: ListTile(leading: Icon(Icons.format_color_fill), title: Text('Page colors & cropping')),
                    ),
                  PopupMenuItem(
                    value: 'goto',
                    child: ListTile(leading: Icon(Icons.numbers), title: Text('Go to page…')),
                  ),
                  PopupMenuItem(
                    value: 'bookmarks',
                    child: ListTile(leading: Icon(Icons.bookmarks_outlined), title: Text('Bookmarks')),
                  ),
                  PopupMenuItem(
                    value: 'zin',
                    child: ListTile(leading: Icon(Icons.zoom_in), title: Text('Zoom in')),
                  ),
                  PopupMenuItem(
                    value: 'zout',
                    child: ListTile(leading: Icon(Icons.zoom_out), title: Text('Zoom out')),
                  ),
                  PopupMenuItem(
                    value: 'fit',
                    child: ListTile(leading: Icon(Icons.width_full_outlined), title: Text('Fit width')),
                  ),
                  PopupMenuItem(
                    value: 'fitpage',
                    child: ListTile(leading: Icon(Icons.fit_screen_outlined), title: Text('Fit whole page')),
                  ),
                  if (narrow) ...[
                    PopupMenuItem(
                      value: 'two',
                      child: ListTile(
                        leading: Icon(
                          settings.twoPages ? Icons.insert_drive_file_outlined : Icons.auto_stories_outlined,
                        ),
                        title: Text(settings.twoPages ? 'One page' : 'Two pages side by side'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'cw',
                      child: ListTile(leading: Icon(Icons.rotate_90_degrees_cw_outlined), title: Text('Rotate right')),
                    ),
                  ],
                  PopupMenuItem(
                    value: 'ccw',
                    child: ListTile(leading: Icon(Icons.rotate_90_degrees_ccw_outlined), title: Text('Rotate left')),
                  ),
                  PopupMenuItem(
                    value: 'progress',
                    child: ListTile(
                      leading: const Icon(Icons.linear_scale),
                      title: Text(settings.showProgressBar ? 'Hide progress bar' : 'Show progress bar'),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'full',
                    child: ListTile(leading: Icon(Icons.fullscreen), title: Text('Full screen')),
                  ),
                  PopupMenuItem(
                    value: 'close',
                    child: ListTile(leading: Icon(Icons.close), title: Text('Close tab')),
                  ),
                ],
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  /// Wide: book title over chapter. Narrow: chapter over page number.
  Widget _titleBlock(BuildContext context, int chapter, bool narrow) {
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final chapterTitle = chapter >= 0 ? c.flatOutline[chapter].node.title.trim() : null;
    final page = c.pageCount > 0 ? 'Page ${c.pageLabel(c.currentPage)} of ${c.pageCount}' : null;
    final (top, bottom) = narrow
        ? (chapterTitle ?? page ?? c.book.displayTitle, chapterTitle != null ? page : null)
        : (c.book.displayTitle, chapterTitle);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(top, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall),
        if (bottom != null) Text(bottom, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted),
      ],
    );
  }

  Widget _bottomBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final n = c.pageCount;
    final shown = _sliderValue?.round() ?? c.currentPage;
    return Material(
      color: scheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: n > 1
                    ? Slider(
                        value: (_sliderValue ?? c.currentPage.toDouble()).clamp(0, n - 1.0),
                        max: n - 1.0,
                        onChanged: (v) => setState(() => _sliderValue = v),
                        onChangeEnd: (v) {
                          setState(() => _sliderValue = null);
                          c.goToPage(v.round());
                        },
                      )
                    : const SizedBox(),
              ),
              InkWell(
                onTap: _goToPageDialog,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Text(
                    '${c.pageLabel(shown)} / $n  ·  ${((c.spreadOf(shown).last + 1) / n * 100).round()}%',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchPill() {
    final scheme = Theme.of(context).colorScheme;
    final label = c.searching && c.hits.isEmpty
        ? 'Searching…'
        : c.hits.isEmpty
        ? 'No matches'
        : '${c.hitIndex + 1} / ${c.hits.length}${c.searching ? '+' : ''}';
    return Center(
      child: Material(
        elevation: 4,
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_up),
                color: scheme.onInverseSurface,
                onPressed: c.hits.isEmpty ? null : c.prevHit,
              ),
              InkWell(
                onTap: () => openPanel(2),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                  child: Text('“${c.query}”  $label', style: TextStyle(color: scheme.onInverseSurface)),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_down),
                color: scheme.onInverseSurface,
                onPressed: c.hits.isEmpty ? null : c.nextHit,
              ),
              IconButton(
                icon: const Icon(Icons.close),
                color: scheme.onInverseSurface,
                onPressed: () {
                  _searchText.clear();
                  c.clearSearch();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------

class _SidePanel extends StatelessWidget {
  const _SidePanel({
    required this.controller,
    required this.tabs,
    required this.searchText,
    required this.searchFocus,
    required this.onNavigate,
    this.onClose,
  });

  final ReaderController controller;
  final TabController tabs;
  final TextEditingController searchText;
  final FocusNode searchFocus;
  final VoidCallback onNavigate;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: tabs,
                  labelPadding: EdgeInsets.zero,
                  labelStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  unselectedLabelStyle: const TextStyle(fontSize: 12.5),
                  tabs: const [
                    Tab(icon: Icon(Icons.toc), text: 'Contents'),
                    Tab(icon: Icon(Icons.bookmarks_outlined), text: 'Bookmarks'),
                    Tab(icon: Icon(Icons.search), text: 'Search'),
                  ],
                ),
              ),
              if (onClose != null) IconButton(icon: const Icon(Icons.close), onPressed: onClose),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: tabs,
              children: [
                OutlineTree(controller: controller, onNavigate: onNavigate),
                _BookmarksList(controller: controller, onNavigate: onNavigate),
                _SearchTab(controller: controller, text: searchText, focus: searchFocus, onNavigate: onNavigate),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Collapsible chapter tree. The chapter you are in is highlighted and its
/// parents start expanded.
class OutlineTree extends StatefulWidget {
  const OutlineTree({super.key, required this.controller, required this.onNavigate});
  final ReaderController controller;
  final VoidCallback onNavigate;

  @override
  State<OutlineTree> createState() => _OutlineTreeState();
}

class _OutlineTreeState extends State<OutlineTree> {
  final _expanded = <PdfOutlineNode>{};
  bool _initialized = false;

  ReaderController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _expandToCurrent() {
    final idx = c.chapterIndexFor(c.currentPage);
    if (idx < 0) return;
    // Walk back through the flat list collecting ancestors.
    var depth = c.flatOutline[idx].depth;
    for (var i = idx - 1; i >= 0 && depth > 0; i--) {
      if (c.flatOutline[i].depth < depth) {
        _expanded.add(c.flatOutline[i].node);
        depth = c.flatOutline[i].depth;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (c.flatOutline.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('This PDF has no table of contents.', textAlign: TextAlign.center),
        ),
      );
    }
    if (!_initialized) {
      _initialized = true;
      _expandToCurrent();
    }
    final current = c.chapterIndexFor(c.currentPage);
    final currentNode = current >= 0 ? c.flatOutline[current].node : null;
    final rows = <(PdfOutlineNode, int)>[];
    void walk(List<PdfOutlineNode> nodes, int depth) {
      for (final n in nodes) {
        rows.add((n, depth));
        if (_expanded.contains(n)) walk(n.children, depth + 1);
      }
    }

    walk(c.outline, 0);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => setState(() {
                _expanded.addAll(c.flatOutline.where((e) => e.node.children.isNotEmpty).map((e) => e.node));
              }),
              child: const Text('Expand all'),
            ),
            TextButton(onPressed: () => setState(_expanded.clear), child: const Text('Collapse all')),
          ],
        ),
        Expanded(
          child: ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, i) {
              final (node, depth) = rows[i];
              final hasKids = node.children.isNotEmpty;
              final open = _expanded.contains(node);
              final isCurrent = node == currentNode;
              final page = node.dest?.pageNumber;
              return InkWell(
                onTap: () {
                  c.goToDest(node.dest);
                  widget.onNavigate();
                },
                child: Container(
                  color: isCurrent ? scheme.primaryContainer.withValues(alpha: 0.6) : null,
                  padding: EdgeInsets.only(left: 4.0 + depth * 16, right: 12),
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 36,
                        child: hasKids
                            ? IconButton(
                                visualDensity: VisualDensity.compact,
                                iconSize: 20,
                                icon: Icon(open ? Icons.expand_more : Icons.chevron_right),
                                onPressed: () => setState(() => open ? _expanded.remove(node) : _expanded.add(node)),
                              )
                            : null,
                      ),
                      Expanded(
                        child: Text(
                          node.title.trim(),
                          style: TextStyle(fontWeight: depth == 0 || isCurrent ? FontWeight.w600 : null),
                        ),
                      ),
                      if (page != null) Text('$page', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _BookmarksList extends StatelessWidget {
  const _BookmarksList({required this.controller, required this.onNavigate});
  final ReaderController controller;
  final VoidCallback onNavigate;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final marks = c.book.bookmarks;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: FilledButton.tonalIcon(
            onPressed: c.toggleBookmark,
            icon: Icon(c.currentBookmark != null ? Icons.bookmark_remove : Icons.bookmark_add),
            label: Text(
              c.currentBookmark != null
                  ? 'Remove bookmark on page ${c.currentBookmark!.page + 1}'
                  : 'Bookmark page ${c.currentPage + 1}',
            ),
          ),
        ),
        Expanded(
          child: marks.isEmpty
              ? const Center(child: Text('No bookmarks yet.'))
              : ListView.builder(
                  itemCount: marks.length,
                  itemBuilder: (context, i) {
                    final b = marks[i];
                    return ListTile(
                      leading: CircleAvatar(
                        radius: 18,
                        child: Text('${b.page + 1}', style: const TextStyle(fontSize: 12)),
                      ),
                      title: Text(b.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(MaterialLocalizations.of(context).formatShortDate(b.created)),
                      onTap: () {
                        c.goTo(ViewPos(b.page, b.offset));
                        onNavigate();
                      },
                      trailing: PopupMenuButton<String>(
                        onSelected: (v) async {
                          if (v == 'rename') {
                            final name = await promptText(context, 'Rename bookmark', b.label);
                            if (name != null) {
                              b.label = name;
                              library.changed();
                              c.refresh();
                            }
                          } else {
                            marks.remove(b);
                            library.changed();
                            c.refresh();
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'rename', child: Text('Rename')),
                          PopupMenuItem(value: 'delete', child: Text('Delete')),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _SearchTab extends StatelessWidget {
  const _SearchTab({required this.controller, required this.text, required this.focus, required this.onNavigate});
  final ReaderController controller;
  final TextEditingController text;
  final FocusNode focus;
  final VoidCallback onNavigate;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            controller: text,
            focusNode: focus,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search in document',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () {
                  text.clear();
                  c.clearSearch();
                },
              ),
            ),
            onSubmitted: (q) {
              if (q.trim() == c.query && c.hits.isNotEmpty) {
                c.nextHit();
              } else {
                c.search(q).then((_) {});
                // Jump to the first hit once one is found.
                void jumpWhenFound() {
                  if (c.hitIndex >= 0) {
                    c.removeListener(jumpWhenFound);
                    c.showHit(c.hitIndex, record: true);
                  } else if (!c.searching) {
                    c.removeListener(jumpWhenFound);
                  }
                }

                c.addListener(jumpWhenFound);
              }
              focus.requestFocus();
            },
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextButton.icon(
              icon: const Icon(Icons.manage_search, size: 18),
              label: const Text('Search all books'),
              onPressed: () => LibrarySearchScreen.open(context, query: text.text),
            ),
          ),
        ),
        if (c.query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    c.searching
                        ? '${c.hits.length} found · page ${c.searchedPages}/${c.pageCount}'
                        : '${c.hits.length} result${c.hits.length == 1 ? '' : 's'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                if (c.searching)
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              ],
            ),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: c.hits.length,
            itemBuilder: (context, i) {
              final h = c.hits[i];
              final pre = h.snippet.substring(0, h.matchStart.clamp(0, h.snippet.length));
              final mEnd = (h.matchStart + h.matchLength).clamp(0, h.snippet.length);
              final match = h.snippet.substring(h.matchStart.clamp(0, h.snippet.length), mEnd);
              final post = h.snippet.substring(mEnd);
              return ListTile(
                dense: true,
                selected: i == c.hitIndex,
                leading: Text('p${h.page + 1}', style: TextStyle(color: scheme.onSurfaceVariant)),
                title: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: pre.isNotEmpty ? '…$pre' : ''),
                      TextSpan(
                        text: match,
                        style: TextStyle(backgroundColor: scheme.tertiaryContainer, fontWeight: FontWeight.bold),
                      ),
                      TextSpan(text: '$post…'),
                    ],
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () {
                  c.showHit(i, record: true);
                  onNavigate();
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

Future<String?> promptText(BuildContext context, String title, String initial, {String? hint, bool number = false}) {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
        keyboardType: number ? TextInputType.number : null,
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, ctrl.text.trim()), child: const Text('OK')),
      ],
    ),
  );
}

/// Convenience used by the library: open [book] in a tab.
void openBook(Book book) => tabs.open(book);
