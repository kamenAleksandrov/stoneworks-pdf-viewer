import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../file_access.dart';

/// Minimal file browser used on Android, where the system picker would hand
/// back a temporary copy instead of the real file location.
class FileBrowserScreen extends StatefulWidget {
  const FileBrowserScreen({super.key, required this.pickFolder, this.single = false, this.title, this.startDir});

  final bool pickFolder;
  final bool single;
  final String? title;
  final String? startDir;

  @override
  State<FileBrowserScreen> createState() => _FileBrowserScreenState();
}

class _FileBrowserScreenState extends State<FileBrowserScreen> {
  List<String> _roots = [];
  String? _dir;
  List<FileSystemEntity> _entries = [];
  final _selected = <String>{};

  @override
  void initState() {
    super.initState();
    storageRoots().then((r) {
      setState(() => _roots = r);
      var start = widget.startDir;
      while (start != null && !Directory(start).existsSync()) {
        final parent = p.dirname(start);
        start = parent == start ? null : parent;
      }
      _open(start ?? (r.isNotEmpty ? r.first : '/'));
    });
  }

  void _open(String dir) {
    List<FileSystemEntity> entries;
    try {
      entries = Directory(dir).listSync().where((e) {
        final name = p.basename(e.path);
        if (name.startsWith('.')) return false;
        if (e is Directory) return true;
        return !widget.pickFolder && name.toLowerCase().endsWith('.pdf');
      }).toList();
    } catch (_) {
      entries = [];
    }
    entries.sort((a, b) {
      if ((a is Directory) != (b is Directory)) return a is Directory ? -1 : 1;
      return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
    });
    setState(() {
      _dir = dir;
      _entries = entries;
    });
  }

  bool get _atRoot => _dir == null || _roots.contains(_dir) || p.dirname(_dir!) == _dir;

  @override
  Widget build(BuildContext context) {
    final dir = _dir;
    final quick = <(String, String)>[
      if (_roots.isNotEmpty) ('Download', p.join(_roots.first, 'Download')),
      if (_roots.isNotEmpty) ('Documents', p.join(_roots.first, 'Documents')),
      for (final (i, r) in _roots.indexed) (i == 0 ? 'Phone' : 'SD card', r),
    ];
    return PopScope(
      canPop: _atRoot,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && dir != null) _open(p.dirname(dir));
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title ?? (widget.pickFolder ? 'Choose folder' : 'Choose PDFs')),
          actions: [
            if (widget.pickFolder && dir != null)
              TextButton(onPressed: () => Navigator.pop(context, [dir]), child: const Text('Use this folder')),
            if (!widget.pickFolder && _selected.isNotEmpty)
              TextButton(
                onPressed: () => Navigator.pop(context, _selected.toList()),
                child: Text('Add ${_selected.length}'),
              ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(76),
            child: Column(
              children: [
                SizedBox(
                  height: 40,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    children: [
                      for (final (label, path) in quick)
                        if (Directory(path).existsSync())
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ActionChip(label: Text(label), onPressed: () => _open(path)),
                          ),
                    ],
                  ),
                ),
                ListTile(
                  dense: true,
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: _atRoot || dir == null ? null : () => _open(p.dirname(dir)),
                  ),
                  title: Text(dir == null ? '' : prettyPath(dir), maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
        ),
        body: _entries.isEmpty
            ? Center(child: Text(widget.pickFolder ? 'No subfolders' : 'No PDFs or folders here'))
            : ListView.builder(
                itemCount: _entries.length,
                itemBuilder: (context, i) {
                  final e = _entries[i];
                  final name = p.basename(e.path);
                  if (e is Directory) {
                    return ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(name),
                      onTap: () => _open(e.path),
                    );
                  }
                  final selected = _selected.contains(e.path);
                  return ListTile(
                    leading: const Icon(Icons.picture_as_pdf_outlined),
                    title: Text(name),
                    subtitle: Text(_size(e as File)),
                    trailing: widget.single ? null : Checkbox(value: selected, onChanged: (_) => _toggle(e.path)),
                    onTap: () => widget.single ? Navigator.pop(context, [e.path]) : _toggle(e.path),
                  );
                },
              ),
      ),
    );
  }

  void _toggle(String path) => setState(() => _selected.contains(path) ? _selected.remove(path) : _selected.add(path));

  String _size(File f) {
    try {
      final b = f.lengthSync();
      if (b > 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(1)} MB';
      return '${(b / 1024).round()} KB';
    } catch (_) {
      return '';
    }
  }
}
