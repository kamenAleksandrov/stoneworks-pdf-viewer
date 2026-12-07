import 'dart:io';

import 'package:flutter/material.dart';

import 'file_access.dart';
import 'library_store.dart';
import 'platform/windows_integration.dart';
import 'settings.dart';
import 'storage.dart';
import 'widgets/display_settings.dart';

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
                    'and moved files are found again. Files are never copied.',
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
                if (Platform.isWindows) ...[
                  const Divider(height: 32),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('Opening PDFs', style: head),
                  ),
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
