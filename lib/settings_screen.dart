import 'dart:io';

import 'package:flutter/material.dart';

import 'file_access.dart';
import 'library_search.dart';
import 'library_store.dart';
import 'platform/windows_integration.dart';
import 'settings.dart';
import 'storage.dart';
import 'widgets/display_settings.dart';
import 'widgets/package_actions.dart';

/// Scans watched folders: adds new PDFs and re-links moved ones.
Future<(int, int)> scanWatchedFolders() async {
  var added = 0, relinked = 0;
  for (final f in settings.watchedFolders) {
    if (!Directory(f).existsSync()) continue;
    final (a, r) = await library.scanFolder(f, fromScan: true);
    added += a;
    relinked += r;
  }
  library.refreshMissing();
  return (added, relinked);
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _scanning = false;
  bool? _access;
  bool _isDefault = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    hasFileAccess().then((v) => setState(() => _access = v));
    _isDefault = isDefaultPdfApp();
    // Coming back from Windows' Default apps page: show the new state.
    _lifecycle = AppLifecycleListener(onResume: () => setState(() => _isDefault = isDefaultPdfApp()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _setFileIcon(String icon) {
    settings.update((s) => s.pdfFileIcon = icon);
    if (devDataDir == null) registerFileAssociation(icon: PdfFileIcon.values.byName(icon));
  }

  Future<void> _scan() async {
    setState(() => _scanning = true);
    final (a, r) = await scanWatchedFolders();
    if (!mounted) return;
    setState(() => _scanning = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Added $a new PDF${a == 1 ? '' : 's'}, re-linked $r moved file${r == 1 ? '' : 's'}')),
    );
  }

  Future<void> _setKeepCopies(bool on) async {
    settings.update((s) => s.keepCopies = on);
    if (!on) {
      if (library.appCopiesSize().$2 > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Books already kept in the app stay there until you remove them.')),
        );
      }
      return;
    }
    final linked = library.books.where((b) => !library.isAppCopy(b) && !b.missing).toList();
    if (linked.isEmpty || !mounted) return;
    final all = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Keep PDFs in the app'),
        content: Text(
          'Copy the ${linked.length} book${linked.length == 1 ? '' : 's'} already in the library too? '
          'That uses about ${formatBytes(linked.fold(0, (n, b) => n + b.fileSize))} more space.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Only new ones')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Copy them too')),
        ],
      ),
    );
    if (all != true || !mounted) return;
    var copied = 0;
    await runBusy(context, 'Copying ${linked.length} PDFs…', () async {
      for (final b in linked) {
        if (await library.keepCopy(b)) copied++;
      }
    });
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Copied $copied PDF${copied == 1 ? '' : 's'} into the app')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final head = Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary);
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Text('Reading', style: head),
                ),
                const DisplaySettingsPanel(),
                const Divider(height: 32),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                  child: Text('Watched folders', style: head),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    'PDFs in these folders are added to the library automatically on start-up, '
                    'and moved files are found again.',
                  ),
                ),
                for (final f in settings.watchedFolders)
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(prettyPath(f)),
                    subtitle: Directory(f).existsSync() ? null : const Text('Folder not found'),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => settings.update((s) => s.watchedFolders = [...s.watchedFolders]..remove(f)),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('Add folder'),
                        onPressed: () async {
                          final dir = await pickFolder(context, title: 'Watch a folder');
                          if (dir != null && !settings.watchedFolders.contains(dir)) {
                            settings.update((s) => s.watchedFolders = [...s.watchedFolders, dir]);
                            _scan();
                          }
                        },
                      ),
                      FilledButton.tonalIcon(
                        icon: _scanning
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.sync),
                        label: const Text('Scan now'),
                        onPressed: _scanning || settings.watchedFolders.isEmpty ? null : _scan,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 32),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text('Storage & sharing', style: head),
                ),
                ListenableBuilder(
                  listenable: library,
                  builder: (context, _) {
                    final (bytes, count) = library.appCopiesSize();
                    return SwitchListTile(
                      secondary: const Icon(Icons.save_outlined),
                      title: const Text('Keep PDFs in the app'),
                      subtitle: Text(
                        (settings.keepCopies
                                ? 'Added PDFs are copied into the app’s storage, so books keep working '
                                      'when the original files are moved or deleted.'
                                : 'Off: the library only links to your PDFs where they are.') +
                            (count > 0
                                ? '\n$count book${count == 1 ? '' : 's'} kept in the app (${formatBytes(bytes)}).'
                                : ''),
                      ),
                      value: settings.keepCopies,
                      onChanged: _setKeepCopies,
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.ios_share),
                  title: const Text('Export library package…'),
                  subtitle: const Text(
                    'One file with the PDFs and their reading data (progress, bookmarks, bookshelves), '
                    'to move to another device or share.',
                  ),
                  onTap: () => exportPackageFlow(context),
                ),
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: const Text('Import library package…'),
                  subtitle: const Text('Books you already have get the newer progress and any new bookmarks.'),
                  onTap: () => importPackageFlow(context),
                ),
                const _SearchIndexTile(),
                const Divider(height: 32),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text('Opening PDFs', style: head),
                ),
                ListTile(
                  leading: const Icon(Icons.update),
                  title: const Text('When an opened PDF has changed'),
                  subtitle: const Text('The file of a book you have open or keep in the app has new content.'),
                  trailing: DropdownButton<String>(
                    value: settings.changedFile,
                    onChanged: (v) => settings.update((s) => s.changedFile = v ?? 'ask'),
                    items: const [
                      DropdownMenuItem(value: 'ask', child: Text('Ask')),
                      DropdownMenuItem(value: 'update', child: Text('Update')),
                      DropdownMenuItem(value: 'keep', child: Text('Keep old')),
                    ],
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.file_copy_outlined),
                  title: const Text('When a PDF has the name of a book you have'),
                  subtitle: const Text('For example a newer download of the same document.'),
                  trailing: DropdownButton<String>(
                    value: settings.sameNameFile,
                    onChanged: (v) => settings.update((s) => s.sameNameFile = v ?? 'ask'),
                    items: const [
                      DropdownMenuItem(value: 'ask', child: Text('Ask')),
                      DropdownMenuItem(value: 'update', child: Text('Update')),
                      DropdownMenuItem(value: 'keep', child: Text('Open mine')),
                      DropdownMenuItem(value: 'add', child: Text('Add as new')),
                    ],
                  ),
                ),
                if (Platform.isWindows) ...[
                  ListTile(
                    leading: Icon(_isDefault ? Icons.check_circle : Icons.open_in_new),
                    title: Text(_isDefault ? 'This is your default PDF app' : 'Make this the default PDF app'),
                    subtitle: Text(
                      _isDefault
                          ? 'PDFs you double-click open here and are added to the library.'
                          : 'Windows only lets you change this yourself: “Make default” opens Settings → '
                                'Default apps at Stoneworks PDF Viewer; choose it for .pdf there.',
                    ),
                    trailing: _isDefault
                        ? null
                        : FilledButton(onPressed: openDefaultAppSettings, child: const Text('Make default')),
                  ),
                  ListTile(
                    leading: const Icon(Icons.picture_as_pdf_outlined),
                    title: const Text('Icon of PDF files'),
                    subtitle: const Text('What PDFs look like in Explorer while this app opens them.'),
                    trailing: DropdownButton<String>(
                      value: settings.pdfFileIcon,
                      onChanged: (v) => v == null ? null : _setFileIcon(v),
                      items: [
                        const DropdownMenuItem(value: 'pdf', child: Text('PDF document')),
                        if (otherPdfAppIcon() != null || settings.pdfFileIcon == 'other')
                          DropdownMenuItem(value: 'other', child: Text('Same as ${otherPdfAppName()}')),
                        const DropdownMenuItem(value: 'app', child: Text('This app’s icon')),
                      ],
                    ),
                  ),
                ],
                if (Platform.isAndroid) ...[
                  const Divider(height: 32),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('Permissions', style: head),
                  ),
                  ListTile(
                    leading: Icon(_access == true ? Icons.check_circle : Icons.folder_off_outlined),
                    title: const Text('All files access'),
                    subtitle: Text(
                      _access == true
                          ? 'Granted: the library can open PDFs where they are.'
                          : 'Needed so the library can link to your PDFs without copying them.',
                    ),
                    trailing: _access == true
                        ? null
                        : FilledButton(
                            onPressed: () async {
                              final ok = await requestFileAccess();
                              setState(() => _access = ok);
                              if (ok) {
                                library.canCheckFiles = true;
                                library.refreshMissing();
                              }
                            },
                            child: const Text('Allow'),
                          ),
                  ),
                ],
                const Divider(height: 32),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text('About', style: head),
                ),
                ListTile(
                  leading: const Icon(Icons.storage_outlined),
                  title: const Text('Library data'),
                  subtitle: SelectableText(appDataDir.path),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Size of the saved text of books (for searching inside all books), with a
/// button to delete it.
class _SearchIndexTile extends StatefulWidget {
  const _SearchIndexTile();

  @override
  State<_SearchIndexTile> createState() => _SearchIndexTileState();
}

class _SearchIndexTileState extends State<_SearchIndexTile> {
  int? _bytes;
  bool _wasPreparing = false;

  @override
  void initState() {
    super.initState();
    librarySearch.addListener(_changed);
    _measure();
  }

  @override
  void dispose() {
    librarySearch.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final preparing = librarySearch.preparing != null;
    if (_wasPreparing != preparing || preparing) _measure();
    _wasPreparing = preparing;
    setState(() {});
  }

  Future<void> _measure() async {
    await librarySearch.prune();
    final b = await librarySearch.indexSize();
    if (mounted) setState(() => _bytes = b);
  }

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    final prep = librarySearch.preparing;
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.manage_search),
          title: const Text('Prepare books for searching'),
          subtitle: Text(
            prep != null
                ? 'Reading “${prep.displayTitle}” · ${librarySearch.preparingLeft} book'
                      '${librarySearch.preparingLeft == 1 ? '' : 's'} to go'
                : 'Reads new books’ text in the background while the app is open, so searching inside '
                      'all books is instant. Off: books are read when you first search.',
          ),
          value: settings.prepareSearch,
          onChanged: (on) {
            settings.update((s) => s.prepareSearch = on);
            on ? librarySearch.scheduleBackground(delay: Duration.zero) : librarySearch.stopBackground();
          },
        ),
        _indexTile(b),
      ],
    );
  }

  Widget _indexTile(int? b) {
    return ListTile(
      leading: const Icon(Icons.inventory_2_outlined),
      title: const Text('Search index'),
      subtitle: Text(
        'Text of the books, saved so searching inside all books is quick'
        '${b == null ? '' : b == 0 ? ' (empty).' : ': ${formatBytes(b)}.'}',
      ),
      trailing: b == null || b == 0
          ? null
          : OutlinedButton(
              onPressed: () async {
                await librarySearch.clearIndex();
                librarySearch.clear();
                _measure();
              },
              child: const Text('Clear'),
            ),
    );
  }
}
