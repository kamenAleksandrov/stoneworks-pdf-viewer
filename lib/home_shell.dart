import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'library/file_drop.dart';
import 'library/library_screen.dart';
import 'library_store.dart';
import 'platform/external_open.dart';
import 'reader/reader_screen.dart';
import 'settings.dart';
import 'tabs.dart';
import 'widgets/setup_prompt.dart';

/// Library + open documents as tabs (like a browser).
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  @override
  void initState() {
    super.initState();
    tabs.addListener(_changed);
    immersive.addListener(_immersiveChanged);
    HardwareKeyboard.instance.addHandler(_onKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showSetupPromptIfNeeded(context);
    });
  }

  static final _keys = <ShortcutActivator, VoidCallback>{
    const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => tabs.close(tabs.active),
    const SingleActivator(LogicalKeyboardKey.tab, control: true): () => tabs.cycle(1),
    const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => tabs.cycle(-1),
    const SingleActivator(LogicalKeyboardKey.f11): () => immersive.value = !immersive.value,
  };

  bool _onKey(KeyEvent e) {
    if (e is KeyUpEvent || !mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    for (final entry in _keys.entries) {
      if (entry.key.accepts(e, HardwareKeyboard.instance)) {
        entry.value();
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    tabs.removeListener(_changed);
    immersive.removeListener(_immersiveChanged);
    super.dispose();
  }

  void _changed() {
    if (tabs.current == null && immersive.value) immersive.value = false;
    if (mounted) setState(() {});
  }

  void _immersiveChanged() {
    SystemChrome.setEnabledSystemUIMode(immersive.value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final current = tabs.current;
    final showStrip = tabs.tabs.isNotEmpty && !(immersive.value && current != null);

    return PopScope(
      canPop: current == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (immersive.value) {
          immersive.value = false;
        } else if (current != null && current.canGoBack) {
          current.goBack();
        } else {
          tabs.showLibrary();
        }
      },
      child: Scaffold(
        // Each page decides for itself how to make room for the keyboard.
        resizeToAvoidBottomInset: false,
        body: DropTarget(
          enable: Platform.isWindows || Platform.isLinux || Platform.isMacOS,
          onDragEntered: (d) => fileDrag.value = d.globalPosition,
          onDragUpdated: (d) => fileDrag.value = d.globalPosition,
          onDragExited: (_) => fileDrag.value = null,
          onDragDone: (d) {
            fileDrag.value = null;
            _onDrop([for (final f in d.files) f.path], d.globalPosition);
          },
          child: Stack(
            children: [
              Column(
                children: [
                  if (showStrip) _TabStrip(),
                  Expanded(
                    // The tab strip already keeps clear of the status bar:
                    // without this the page below would leave that gap again.
                    child: MediaQuery.removePadding(
                      context: context,
                      removeTop: showStrip,
                      child: IndexedStack(
                        index: tabs.active + 1,
                        children: [
                          const LibraryScreen(),
                          for (final t in tabs.tabs) ReaderScreen(key: ObjectKey(t), controller: t),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              Positioned.fill(child: _DropOverlay(reading: current != null)),
            ],
          ),
        ),
      ),
    );
  }

  /// Files dropped from Explorer: opened as tabs while reading, otherwise
  /// handed to the library (which may put them on a bookshelf).
  Future<void> _onDrop(List<String> paths, Offset position) async {
    if (paths.isEmpty) return;
    final library_ = libraryDropHandler;
    if (tabs.current == null && library_ != null) {
      await library_(paths, position);
      return;
    }
    final folders = paths.where((f) => Directory(f).existsSync()).toList();
    for (final f in paths.where((f) => !folders.contains(f) && f.toLowerCase().endsWith('.pdf')).take(10)) {
      await openExternalPath(f);
    }
    final books = await library.importPaths(folders);
    for (final b in books.take(10)) {
      tabs.open(b);
    }
  }
}

/// Shown while files are dragged over the window.
class _DropOverlay extends StatelessWidget {
  const _DropOverlay({required this.reading});
  final bool reading;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: ValueListenableBuilder<Offset?>(
        valueListenable: fileDrag,
        builder: (context, pos, _) => AnimatedOpacity(
          opacity: pos == null ? 0 : 1,
          duration: const Duration(milliseconds: 120),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.06),
              border: Border.all(color: scheme.primary, width: 3),
            ),
            alignment: Alignment.bottomCenter,
            padding: const EdgeInsets.only(bottom: 32),
            child: Material(
              color: scheme.primaryContainer,
              elevation: 4,
              borderRadius: BorderRadius.circular(24),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.file_download_outlined, color: scheme.onPrimaryContainer),
                    const SizedBox(width: 8),
                    Text(
                      reading ? 'Drop to open in a new tab' : 'Drop to add to the library — or onto a bookshelf',
                      style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabStrip extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              ListenableBuilder(
                listenable: Listenable.merge([library, settings]),
                builder: (context, _) => _Tab(
                  selected: tabs.active == -1,
                  icon: Icons.local_library_outlined,
                  label: library.libraries.length > 1 ? library.viewName : 'Library',
                  onTap: tabs.showLibrary,
                ),
              ),
              for (final (i, t) in tabs.tabs.indexed)
                _Tab(
                  selected: tabs.active == i,
                  icon: Icons.description_outlined,
                  label: t.book.displayTitle,
                  onTap: () => tabs.activate(i),
                  onClose: () => tabs.close(i),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.selected, required this.icon, required this.label, required this.onTap, this.onClose});
  final bool selected;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Listener(
      onPointerDown: (e) {
        if (e.buttons == kMiddleMouseButton) onClose?.call();
      },
      child: Material(
        color: selected ? scheme.surfaceContainer : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 220),
            padding: EdgeInsets.only(left: 12, right: onClose == null ? 12 : 0),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: selected ? scheme.primary : Colors.transparent, width: 2)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: selected ? scheme.primary : scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: selected ? FontWeight.w600 : null, fontSize: 13),
                  ),
                ),
                if (onClose != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    tooltip: 'Close (Ctrl+W)',
                    icon: const Icon(Icons.close),
                    onPressed: onClose,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
