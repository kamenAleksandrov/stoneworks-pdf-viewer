import 'package:flutter/material.dart';

import '../library_search.dart';
import '../library_store.dart';
import '../settings.dart';
import 'display_settings.dart';

/// Bump when the questions change, so everyone sees the new ones once.
const setupQuestionsVersion = 2;

/// Asks the first-start questions once (also after an update that adds new
/// ones). Everything can be changed later in Settings.
Future<void> showSetupPromptIfNeeded(BuildContext context) async {
  if (settings.setupVersion >= setupQuestionsVersion) return;
  var keepCopies = settings.keepCopies;
  // Only suggested the first time: later on, keep what the user chose.
  var prepareSearch = settings.setupVersion == 0 || settings.prepareSearch;
  final hasBooks = library.books.isNotEmpty;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(hasBooks ? 'New options' : 'Welcome to Stoneworks PDF Viewer'),
        contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text('A couple of choices before you start. You can change them any time in Settings.'),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Text('Which colors do you want to read in?', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Text(
                    '“Original” shows PDFs as they are. The others change the paper and text colors '
                    'and leave pictures alone.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  // Applied right away, so the app around the dialog is the preview.
                  child: ThemeSwatches(
                    selected: settings.active,
                    onPick: (t) => setState(
                      () => settings.update(
                        (s) => s
                          ..theme = t
                          ..followSystem = false,
                        affectsRendering: true,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  secondary: const Icon(Icons.manage_search),
                  title: const Text('Search inside all books'),
                  subtitle: const Text(
                    'Reads the text of your books in the background while the app is open, so you can '
                    'search every book at once instantly. Uses a little storage (about 1 MB per 1000 pages).',
                  ),
                  value: prepareSearch,
                  onChanged: (v) => setState(() => prepareSearch = v),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.save_outlined),
                  title: const Text('Keep PDFs in the app'),
                  subtitle: Text(
                    'Copies PDFs you add into the app’s storage, so books keep working if the original '
                    'files are moved or deleted. Off: the library only links to your files and uses no '
                    'extra space.'
                    '${hasBooks && keepCopies && !settings.keepCopies ? '\nBooks already in the library stay linked; Settings can copy them too.' : ''}',
                  ),
                  value: keepCopies,
                  onChanged: (v) => setState(() => keepCopies = v),
                ),
              ],
            ),
          ),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Done'))],
      ),
    ),
  );
  if (ok != true) return;
  settings.update(
    (s) => s
      ..keepCopies = keepCopies
      ..prepareSearch = prepareSearch
      ..setupVersion = setupQuestionsVersion,
  );
  if (prepareSearch) {
    librarySearch.scheduleBackground(delay: const Duration(seconds: 2));
  } else {
    librarySearch.stopBackground();
  }
}
