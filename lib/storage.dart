import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

late Directory appDataDir;

/// Developer testing: STONEWORKS_DATA_DIR runs the app on a separate data
/// folder, as a separate window (no hand-off to an open window, no file
/// association changes), so tests never touch the real library.
final String? devDataDir = Platform.environment['STONEWORKS_DATA_DIR'];

Future<void> initStorage() async {
  appDataDir = devDataDir != null ? Directory(devDataDir!) : await getApplicationSupportDirectory();
  await appDataDir.create(recursive: true);
}

Future<Map<String, dynamic>?> readJson(String name) async {
  final f = File(p.join(appDataDir.path, name));
  if (!await f.exists()) return null;
  try {
    return (jsonDecode(await f.readAsString()) as Map).cast<String, dynamic>();
  } catch (_) {
    return null;
  }
}

/// Writes atomically (temp file + rename) so a crash never corrupts the library.
Future<void> writeJson(String name, Map<String, dynamic> data) async {
  final f = File(p.join(appDataDir.path, name));
  final tmp = File('${f.path}.tmp');
  await tmp.writeAsString(const JsonEncoder.withIndent(' ').convert(data), flush: true);
  if (await f.exists()) await f.delete();
  await tmp.rename(f.path);
}

/// Serializes saves and coalesces bursts of changes into one write.
class DebouncedSaver {
  DebouncedSaver(this._save, {this.delay = const Duration(milliseconds: 600)});
  final Future<void> Function() _save;
  final Duration delay;
  bool _scheduled = false;
  Future<void> _running = Future.value();

  void schedule() {
    if (_scheduled) return;
    _scheduled = true;
    Future.delayed(delay, flush);
  }

  Future<void> flush() {
    _scheduled = false;
    _running = _running.then((_) => _save()).catchError((_) {});
    return _running;
  }
}
