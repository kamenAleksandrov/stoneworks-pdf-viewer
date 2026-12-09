import 'package:flutter/material.dart';

import '../library_search.dart';
import '../library_store.dart';
import '../settings.dart';

/// Bump when the questions change, so everyone sees the new ones once.
const setupQuestionsVersion = 1;

/// Asks the first-start questions once (also after an update that adds new
/// ones). Everything can be changed later in Settings.
Future<void> showSetupPromptIfNeeded(BuildContext context) async {
  if (settings.setupVersion >= setupQuestionsVersion) return;
  var keepCopies = settings.keepCopies;
  var prepareSearch = true;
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
                const SizedBox(height: 8),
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
