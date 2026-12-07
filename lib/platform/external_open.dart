import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../file_access.dart';
import '../library_store.dart';
import '../tabs.dart';

/// Shows short messages from code that has no BuildContext.
final messengerKey = GlobalKey<ScaffoldMessengerState>();

void _toast(String text) =>
    messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 4)));

/// Opens a PDF given by path (command line, "Open with", another instance),
/// adding it to the library as a link to the file.
Future<void> openExternalPath(String path) async {
  if (!File(path).existsSync()) return;
  final book = await library.importFile(path);
  if (book != null) tabs.open(book);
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
