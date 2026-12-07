import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'library/file_browser.dart';

/// On Android the library works with real file paths (so nothing is copied),
/// which needs "All files access". Desktop needs nothing.
Future<bool> hasFileAccess() async {
  if (!Platform.isAndroid) return true;
  if (await Permission.manageExternalStorage.isGranted) return true;
  return Permission.storage.isGranted;
}

Future<bool> requestFileAccess() async {
  if (!Platform.isAndroid) return true;
  if (await Permission.manageExternalStorage.request().isGranted) return true;
  return (await Permission.storage.request()).isGranted;
}

/// Root folders of all storage volumes (internal storage, SD cards).
Future<List<String>> storageRoots() async {
  if (!Platform.isAndroid) return [];
  final roots = <String>{'/storage/emulated/0'};
  try {
    final dirs = await getExternalStorageDirectories() ?? [];
    for (final d in dirs) {
      final i = d.path.indexOf('/Android/');
      if (i > 0) roots.add(d.path.substring(0, i));
    }
  } catch (_) {}
  return roots.toList();
}

Future<List<String>> pickPdfFiles(BuildContext context) async {
  if (Platform.isAndroid) {
    if (!await _ensureAccess(context)) return [];
    if (!context.mounted) return [];
    return await Navigator.push<List<String>>(
          context,
          MaterialPageRoute(builder: (_) => const FileBrowserScreen(pickFolder: false)),
        ) ??
        [];
  }
  final res = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['pdf'],
    allowMultiple: true,
    dialogTitle: 'Add PDFs to library',
  );
  return res?.paths.whereType<String>().toList() ?? [];
}

Future<String?> pickFolder(BuildContext context, {String title = 'Choose a folder'}) async {
  if (Platform.isAndroid) {
    if (!await _ensureAccess(context)) return null;
    if (!context.mounted) return null;
    final r = await Navigator.push<List<String>>(
      context,
      MaterialPageRoute(builder: (_) => FileBrowserScreen(pickFolder: true, title: title)),
    );
    return r?.firstOrNull;
  }
  return FilePicker.getDirectoryPath(dialogTitle: title);
}

/// Picks a single PDF (used to locate a moved file).
Future<String?> pickSinglePdf(BuildContext context, {String? startDir}) async {
  if (Platform.isAndroid) {
    if (!await _ensureAccess(context)) return null;
    if (!context.mounted) return null;
    final r = await Navigator.push<List<String>>(
      context,
      MaterialPageRoute(builder: (_) => FileBrowserScreen(pickFolder: false, single: true, startDir: startDir)),
    );
    return r?.firstOrNull;
  }
  final res = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['pdf'],
    initialDirectory: startDir != null && Directory(startDir).existsSync() ? startDir : null,
    dialogTitle: 'Locate file',
  );
  return res?.paths.firstOrNull;
}

Future<bool> _ensureAccess(BuildContext context) async {
  if (await hasFileAccess()) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Allow file access'),
      content: const Text(
        'The library links to your PDFs where they are instead of copying them. '
        'For that, Android needs "All files access" for this app.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue')),
      ],
    ),
  );
  if (ok != true) return false;
  return requestFileAccess();
}

String prettyPath(String path) {
  if (Platform.isAndroid && path.startsWith('/storage/emulated/0')) {
    return 'Phone${path.substring('/storage/emulated/0'.length)}';
  }
  return path;
}

String folderOf(String path) => p.dirname(path);

/// Picks an image file (for a book cover). Returns its path.
Future<String?> pickImageFile() async {
  final res = await FilePicker.pickFiles(type: FileType.image, dialogTitle: 'Choose a cover image');
  return res?.paths.firstOrNull;
}
