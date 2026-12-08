import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../file_access.dart';
import '../library_package.dart';
import '../library_store.dart';
import '../models.dart';

String formatBytes(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(b / 1024).ceil()} KB';
}

/// Runs [work] behind a "please wait" dialog.
Future<T> runBusy<T>(BuildContext context, String text, Future<T> Function() work) async {
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
            const SizedBox(width: 20),
            Expanded(child: Text(text)),
          ],
        ),
      ),
    ),
  );
  try {
    return await work();
  } finally {
    nav.pop();
  }
}

void _toast(BuildContext context, String text) {
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

/// Asks what to export (which library, with or without the PDFs), then
/// saves or shares the package. [books] given: export just those.
Future<void> exportPackageFlow(BuildContext context, {List<Book>? books, String? name}) async {
  String scope = books != null ? ':given' : (library.current?.id ?? LibraryStore.allLibraries);
  var includePdfs = true;
  List<Book> chosen() => switch (scope) {
    ':given' => books!,
    LibraryStore.allLibraries => library.books.toList(),
    final id => library.books.where((b) => b.libraryId == id).toList(),
  };
  String title() => switch (scope) {
    ':given' => name ?? 'Books',
    LibraryStore.allLibraries => 'All libraries',
    final id => library.libraryById(id)?.name ?? 'Library',
  };
  int size(List<Book> list) {
    var n = 0;
    for (final b in list) {
      try {
        n += File(b.path).lengthSync();
      } catch (_) {}
    }
    return n;
  }

  final android = Platform.isAndroid;
  final how = await showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final list = chosen();
        return AlertDialog(
          title: const Text('Export library package'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'One file with the books and their reading data: progress, bookmarks, '
                  'bookshelves and covers. Import it on another device, or send it to someone.',
                ),
                const SizedBox(height: 12),
                if (books == null && library.libraries.length > 1)
                  DropdownButton<String>(
                    isExpanded: true,
                    value: scope,
                    onChanged: (v) => setState(() => scope = v ?? scope),
                    items: [
                      for (final l in library.libraries) DropdownMenuItem(value: l.id, child: Text(l.name)),
                      const DropdownMenuItem(value: LibraryStore.allLibraries, child: Text('All libraries')),
                    ],
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Include the PDF files'),
                  subtitle: Text(
                    includePdfs
                        ? '${list.length} book${list.length == 1 ? '' : 's'}, about ${formatBytes(size(list))}'
                        : 'Reading data only: it is matched to the same PDFs on the other device',
                  ),
                  value: includePdfs,
                  onChanged: (v) => setState(() => includePdfs = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            if (android)
              OutlinedButton.icon(
                icon: const Icon(Icons.save_alt),
                label: const Text('Save'),
                onPressed: list.isEmpty ? null : () => Navigator.pop(context, 'save'),
              ),
            FilledButton.icon(
              icon: Icon(android ? Icons.share : Icons.save_alt),
              label: Text(android ? 'Share' : 'Save…'),
              onPressed: list.isEmpty ? null : () => Navigator.pop(context, android ? 'share' : 'save'),
            ),
          ],
        );
      },
    ),
  );
  if (how == null || !context.mounted) return;
  final list = chosen();
  final fileName = packageFileName(title());

  // Where the package is written: straight to the chosen file on desktop, to
  // a temporary file on Android (then shared or copied to a folder).
  String? dest;
  String? folder;
  if (!android) {
    dest = await FilePicker.saveFile(
      dialogTitle: 'Save library package',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (dest == null) return;
    if (!dest.toLowerCase().endsWith('.zip')) dest = '$dest.zip';
  } else {
    if (how == 'save') {
      folder = await pickFolder(context, title: 'Save package in');
      if (folder == null) return;
    }
    final tmp = Directory(p.join((await getTemporaryDirectory()).path, 'packages'));
    try {
      tmp.deleteSync(recursive: true); // earlier shares are done by now
    } catch (_) {}
    tmp.createSync(recursive: true);
    dest = p.join(tmp.path, fileName);
  }
  if (!context.mounted) return;

  final ExportResult r;
  try {
    r = await runBusy(context, 'Packing ${list.length} book${list.length == 1 ? '' : 's'}…', () async {
      final r = await exportPackage(list, dest!, includePdfs: includePdfs);
      if (folder != null) {
        var out = p.join(folder, fileName);
        for (var i = 2; File(out).existsSync(); i++) {
          out = p.join(folder, fileName.replaceFirst(packageExtension, ' ($i)$packageExtension'));
        }
        await File(dest!).copy(out);
        await File(dest!).delete();
        dest = out;
      }
      return r;
    });
  } catch (e) {
    if (context.mounted) _toast(context, 'Could not export: $e');
    return;
  }
  if (!context.mounted) return;
  final note = r.missing > 0 ? ' (${r.missing} PDF${r.missing == 1 ? ' was' : 's were'} not found)' : '';
  if (how == 'share') {
    await SharePlus.instance.share(ShareParams(files: [XFile(dest!)], subject: title()));
    if (note.isNotEmpty && context.mounted) _toast(context, 'Exported$note');
  } else {
    _toast(context, 'Saved to ${prettyPath(dest!)}$note');
  }
}

/// Picks a package and reads it into the library.
Future<void> importPackageFlow(BuildContext context) async {
  final res = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['zip'],
    dialogTitle: 'Import library package',
  );
  final path = res?.paths.firstOrNull;
  if (path == null || !context.mounted) return;
  try {
    final r = await runBusy(context, 'Importing…', () => importPackage(path));
    final parts = [
      if (r.added > 0) 'added ${r.added} book${r.added == 1 ? '' : 's'}',
      if (r.updated > 0) 'updated ${r.updated}',
      if (r.missing > 0) '${r.missing} without their PDF (shown as missing)',
    ];
    if (context.mounted) _toast(context, parts.isEmpty ? 'Nothing to import' : 'Imported: ${parts.join(', ')}');
  } catch (e) {
    if (context.mounted) _toast(context, e is PackageException ? e.message : 'Could not import: $e');
  }
}
