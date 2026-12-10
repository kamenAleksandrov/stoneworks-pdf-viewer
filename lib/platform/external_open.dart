import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../file_access.dart';
import '../library_store.dart';
import '../models.dart';
import '../settings.dart';
import '../tabs.dart';

final navigatorKey = GlobalKey<NavigatorState>();

/// Shows short messages from code that has no BuildContext.
final messengerKey = GlobalKey<ScaffoldMessengerState>();

void _toast(String text) =>
    messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 4)));

/// Books a question is being shown about, so opening the file again while
/// the dialog is up doesn't stack a second one.
final _asking = <String>{};

/// Opens a PDF given by path ("Open with", another instance, dropped or
/// picked files). A file that is already in the library opens its book; if
/// the content is different, the user chooses whether to update the book.
/// Anything else is added to the library.
Future<Book?> openExternalPath(String path) async {
  if (!File(path).existsSync()) return null;

  Future<Book?> add() async {
    final book = await library.importFile(path);
    if (book != null) tabs.open(book);
    return book;
  }

  final known = await library.findKnown(path);
  if (known == null || known.match == FileMatch.same) return add();
  final book = known.book;
  final ownFile = samePath(book.path, path);

  if (ownFile) {
    final tab = tabs.tabOf(book);
    tabs.open(book);
    // A tab opened just now already shows the file as it is on disk.
    if (tab == null) {
      _toast('“${book.displayTitle}” changed since you last opened it. This is the new version.');
      return book;
    }
    await tab.fileChecked;
    final again = await library.findKnown(path);
    if (again == null || again.match == FileMatch.same) return book;
  }

  final byName = known.match == FileMatch.sameName;
  var action = byName ? settings.sameNameFile : settings.changedFile;
  if (action == 'ask') {
    if (!_asking.add(book.id)) return book;
    try {
      action = await _askVersion(book, path, byName: byName, ownFile: ownFile);
    } finally {
      _asking.remove(book.id);
    }
  }
  switch (action) {
    case 'add':
      return add();
    case 'update':
      final ok = await tabs.reloadAround(book, () => library.updateFrom(book, path));
      _toast(ok ? 'Updated “${book.displayTitle}”' : 'Could not update “${book.displayTitle}”.');
    case 'keep' when byName:
      library.ignored.add(known.hash); // nor should a watched folder add it
      library.changed();
  }
  tabs.open(book);
  return book;
}

/// Asks what to do with a different version of [book]: 'update', 'keep' or
/// (for a file that only shares its name) 'add'.
Future<String> _askVersion(Book book, String path, {required bool byName, required bool ownFile}) async {
  // Started by opening a file: wait for the first frame.
  if (navigatorKey.currentContext == null) await WidgetsBinding.instance.endOfFrame;
  final context = navigatorKey.currentContext;
  if (context == null || !context.mounted) return 'keep';
  var remember = false;
  final title = book.displayTitle;
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(byName ? 'Update this book?' : 'This PDF has changed'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  byName
                      ? '“$title” is already in your library, but this file is different:\n\n'
                            'In the library: ${prettyPath(book.path)}\n'
                            'This file: ${prettyPath(path)}'
                      : ownFile
                      ? '“$title” was changed after you opened it here.'
                      : '“$title” is different from the copy kept in the app.',
                ),
                const SizedBox(height: 12),
                const Text('Updating keeps your reading position, bookmarks and bookshelves.'),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Don’t ask again'),
                  subtitle: const Text('Always do what I choose now. You can change this in Settings.'),
                  value: remember,
                  onChanged: (v) => setState(() => remember = v ?? false),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (byName) TextButton(onPressed: () => Navigator.pop(context, 'add'), child: const Text('Add as new book')),
          TextButton(
            onPressed: () => Navigator.pop(context, 'keep'),
            child: Text(byName ? 'Open the one I have' : 'Keep old version'),
          ),
          FilledButton(onPressed: () => Navigator.pop(context, 'update'), child: const Text('Update')),
        ],
      ),
    ),
  );
  if (choice != null && remember) {
    settings.update((s) => byName ? s.sameNameFile = choice : s.changedFile = choice);
  }
  return choice ?? 'keep';
}

/// Android: files opened from other apps.
class AndroidOpenWith {
  static const _channel = MethodChannel('pdf_reader/open');

  static Future<void> init() async {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') await _handle((call.arguments as Map).cast<String, Object?>());
    });
    final initial = await _channel.invokeMethod<Map>('getInitial');
    if (initial != null) await _handle(initial.cast<String, Object?>());
  }

  static Future<void> _handle(Map<String, Object?> info) async {
    final uri = info['uri'] as String?;
    final name = info['name'] as String?;
    final size = (info['size'] as num?)?.toInt();
    var path = info['path'] as String?;

    // Without "All files access" the real path can't be read: ask once.
    if ((path == null || !File(path).existsSync()) && !await hasFileAccess()) {
      if (await requestFileAccess()) {
        library.canCheckFiles = true;
        library.refreshMissing();
        if (uri != null) path = await _channel.invokeMethod<String>('resolve', uri);
      }
    }
    if (path != null && File(path).existsSync()) {
      await openExternalPath(path);
      return;
    }

    // The app that sent the file hid its location. Find it by name and size.
    if (name != null) {
      bool same(String f) {
        try {
          return p.basename(f) == name && (size == null || File(f).lengthSync() == size);
        } catch (_) {
          return false;
        }
      }

      final known = library.books.where((b) => !b.missing && same(b.path)).firstOrNull;
      if (known != null) {
        tabs.open(known);
        return;
      }
      if (await hasFileAccess()) {
        _toast('Looking for “$name” on your phone…');
        for (final root in await storageRoots()) {
          final hit = (await findPdfs(root)).where(same).firstOrNull;
          if (hit != null) {
            await openExternalPath(hit);
            return;
          }
        }
      }
    }

    // Last resort: keep a copy inside the app so it can still be read.
    if (uri == null) return;
    final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'Opened files'));
    final dest = p.join(dir.path, name ?? 'document.pdf');
    final ok = File(dest).existsSync() && (size == null || File(dest).lengthSync() == size)
        ? true
        : await _channel.invokeMethod<bool>('copyTo', {'uri': uri, 'dest': dest}) ?? false;
    if (!ok) {
      _toast('Could not open this file.');
      return;
    }
    await openExternalPath(dest);
    _toast('The sending app hid where this file is, so a copy was saved in the app.');
  }
}
