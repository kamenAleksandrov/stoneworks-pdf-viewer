import 'dart:async';
import 'dart:io';

import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import 'file_access.dart';
import 'home_shell.dart';
import 'library_search.dart';
import 'library_store.dart';
import 'platform/external_open.dart';
import 'platform/windows_integration.dart';
import 'reader/reader_controller.dart';
import 'settings.dart';
import 'settings_screen.dart';
import 'storage.dart';
import 'tabs.dart';

Future<void> main(List<String> args) async {
  final files = [
    for (final a in args)
      if (a.toLowerCase().endsWith('.pdf')) File(a).absolute.path,
  ];
  // Windows: if the app is already open, give it the files and quit
  // (before this window is ever shown).
  if (singleInstance && await forwardToRunningInstance(files)) exit(0);

  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize(dismissPdfiumWasmWarnings: true);
  await initStorage();
  await settings.load();
  settings.watchSystemTheme();
  await library.load();
  library.canCheckFiles = await hasFileAccess();
  library.refreshMissing();

  askPdfPassword = _askPassword;
  runApp(const PdfReaderApp());
  tabs.restore();

  // Listen before opening our own files: that may wait for an answer.
  if (singleInstance) {
    unawaited(
      listenForOtherInstances((paths) async {
        for (final f in paths) {
          await openExternalPath(f);
        }
      }),
    );
  }
  // "Open with…" / double-click passes the file path as an argument.
  unawaited(() async {
    for (final f in files) {
      await openExternalPath(f);
    }
  }());
  if (Platform.isWindows && devDataDir == null) {
    registerFileAssociation(
      icon: PdfFileIcon.values.asNameMap()[settings.pdfFileIcon] ?? PdfFileIcon.pdf,
    );
  }
  unawaited(AndroidOpenWith.init());
  // Pick up new / moved files in watched folders in the background.
  if (library.canCheckFiles && settings.watchedFolders.isNotEmpty) {
    unawaited(scanWatchedFolders());
  }
  // Read books' text for searching, if the user turned that on.
  librarySearch.attach();
}

Future<String?> _askPassword(String title) async {
  final context = navigatorKey.currentContext;
  if (context == null) return null;
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Password required'),
      content: TextField(
        controller: ctrl,
        obscureText: true,
        autofocus: true,
        decoration: InputDecoration(labelText: 'Password for “$title”'),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, ctrl.text), child: const Text('Open')),
      ],
    ),
  );
}

class PdfReaderApp extends StatefulWidget {
  const PdfReaderApp({super.key});

  @override
  State<PdfReaderApp> createState() => _PdfReaderAppState();
}

class _PdfReaderAppState extends State<PdfReaderApp> with WidgetsBindingObserver {
  late final AppLifecycleListener _exitListener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Desktop: save reading positions before the window closes.
    _exitListener = AppLifecycleListener(
      onExitRequested: () async {
        for (final t in tabs.tabs) {
          t.saveProgress();
        }
        await Future.wait([library.flush(), settings.flush()]);
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _exitListener.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      for (final t in tabs.tabs) {
        t.saveProgress();
      }
      library.flush();
    } else if (state == AppLifecycleState.resumed) {
      // Files may have been moved/deleted or permission granted meanwhile.
      hasFileAccess().then((ok) {
        library.canCheckFiles = ok;
        library.refreshMissing();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        navigatorKey: navigatorKey,
        scaffoldMessengerKey: messengerKey,
        title: 'Stoneworks PDF Viewer',
        debugShowCheckedModeBanner: false,
        theme: settings.appTheme,
        home: const HomeShell(),
      ),
    );
  }
}
