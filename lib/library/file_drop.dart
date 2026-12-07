import 'package:flutter/material.dart';

/// PC: files dragged in from Explorer.

/// Global position of a file drag over the window (null: none in progress).
final fileDrag = ValueNotifier<Offset?>(null);

/// Set by the library while it exists: handles files dropped while it is
/// the visible page.
Future<void> Function(List<String> paths, Offset globalPosition)? libraryDropHandler;

/// Areas files can be dropped onto (bookshelves), by id.
final dropAreas = <String, BuildContext>{};

bool _contains(BuildContext context, Offset global) {
  if (!context.mounted) return false;
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.attached || !box.hasSize) return false;
  return (box.localToGlobal(Offset.zero) & box.size).contains(global);
}

/// Id of the drop area under [global], if any.
String? dropAreaAt(Offset global) {
  for (final e in dropAreas.entries) {
    if (_contains(e.value, global)) return e.key;
  }
  return null;
}

/// Registers its child as drop area [id] and rebuilds it with whether a
/// file drag is over it.
class FileDropArea extends StatefulWidget {
  const FileDropArea({super.key, required this.id, required this.builder});
  final String id;
  final Widget Function(BuildContext context, bool hovering) builder;

  @override
  State<FileDropArea> createState() => _FileDropAreaState();
}

class _FileDropAreaState extends State<FileDropArea> {
  @override
  void initState() {
    super.initState();
    dropAreas[widget.id] = context;
  }

  @override
  void didUpdateWidget(FileDropArea old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      if (dropAreas[old.id] == context) dropAreas.remove(old.id);
      dropAreas[widget.id] = context;
    }
  }

  @override
  void dispose() {
    if (dropAreas[widget.id] == context) dropAreas.remove(widget.id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Offset?>(
    valueListenable: fileDrag,
    builder: (context, pos, _) => widget.builder(context, pos != null && _contains(this.context, pos)),
  );
}
