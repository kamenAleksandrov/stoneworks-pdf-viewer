import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A grid whose items can be dragged to new places after a long press, like
/// an Android home screen: the other items slide out of the way while
/// dragging, and the list scrolls when the item is held near an edge.
///
/// Items can also be dropped *onto* another item (a book onto a bookshelf),
/// and the number of columns can be changed by pinching or Ctrl+scrolling.
class ReorderGrid<T extends Object> extends StatefulWidget {
  const ReorderGrid({
    super.key,
    required this.items,
    required this.idOf,
    required this.itemBuilder,
    required this.onReorder,
    this.groupOf,
    this.canDropOnto,
    this.onDropOnto,
    this.columns,
    this.onColumnsChanged,
    this.dragEnabled = true,
    this.reorderEnabled = true,
    this.maxCrossAxisExtent = 170,
    this.childAspectRatio = 0.56,
    this.spacing = 12,
    this.padding = EdgeInsets.zero,
  });

  final List<T> items;
  final Object Function(T item) idOf;

  /// [dropTarget]: an item is being held over this one, ready to drop onto it.
  final Widget Function(BuildContext context, T item, bool dropTarget) itemBuilder;

  /// Called with the new order when a drag ends somewhere new.
  final void Function(List<T> order) onReorder;

  /// Items only move among items of the same group (groups must be contiguous).
  final int Function(T item)? groupOf;

  /// Whether [dragged] can be dropped onto [target] (held over its middle).
  final bool Function(T dragged, T target)? canDropOnto;
  final void Function(T dragged, T target)? onDropOnto;

  /// Fixed number of columns; null fits as many as [maxCrossAxisExtent] allows.
  final int? columns;

  /// Pinch or Ctrl+scroll asked for this many columns.
  final void Function(int columns)? onColumnsChanged;
  final bool dragEnabled;

  /// False: items can only be dropped onto others, not moved.
  final bool reorderEnabled;
  final double maxCrossAxisExtent, childAspectRatio, spacing;
  final EdgeInsets padding;

  @override
  State<ReorderGrid<T>> createState() => _ReorderGridState<T>();
}

class _ReorderGridState<T extends Object> extends State<ReorderGrid<T>> {
  final _scroll = ScrollController();
  final _stackKey = GlobalKey();
  List<T>? _order; // live order while dragging
  T? _dragged;
  T? _dropTarget; // item the dragged one would be dropped onto
  Offset? _pointer; // global position of the drag
  Timer? _autoScroll;

  // Where items can also be dropped onto others, a slot only opens up after
  // the item rests there briefly; otherwise passing by would push the target
  // away before it could be reached.
  Timer? _settle;
  int? _pendingSlot;

  // Layout of the last build.
  int _cols = 1;
  double _cellW = 0, _cellH = 0;

  // Pinch-to-zoom (touch) and trackpad pinch.
  final _touches = <int, Offset>{};
  double? _pinchBase; // finger spread when the current step began
  double _panZoomBase = 1;
  bool _panZooming = false;
  double _liveScale = 1; // visual scale while pinching, between steps
  Offset _focal = Offset.zero; // pinch center, in the viewport
  _Anchor? _anchor; // item to keep in place after the columns change
  late final _physics = _LockablePhysics(() => _touches.length >= 2 || _panZooming);

  @override
  void dispose() {
    _autoScroll?.cancel();
    _settle?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Offset _cellOrigin(int i) => Offset(
    widget.padding.left + (i % _cols) * (_cellW + widget.spacing),
    widget.padding.top + (i ~/ _cols) * (_cellH + widget.spacing),
  );

  int _group(T item) => widget.groupOf?.call(item) ?? 0;

  /// Reorders (or picks a drop target) for the slot under the pointer.
  void _updateTarget() {
    final order = _order, dragged = _dragged, pointer = _pointer;
    final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (order == null || dragged == null || pointer == null || box == null) return;
    final local = box.globalToLocal(pointer);
    final fx = (local.dx - widget.padding.left) / (_cellW + widget.spacing);
    final fy = (local.dy - widget.padding.top) / (_cellH + widget.spacing);
    final col = fx.floor().clamp(0, _cols - 1);
    final row = fy.floor();
    final slot = row * _cols + col;
    final from = order.indexOf(dragged);

    // Held over the middle of an item that accepts it: drop onto it.
    if (slot >= 0 && slot < order.length && order[slot] != dragged) {
      final under = order[slot];
      final inX = fx - fx.floor(), inY = fy - fy.floor();
      final middle = inX > 0.15 && inX < 0.85 && inY > 0.1 && inY < 0.9;
      if (widget.canDropOnto?.call(dragged, under) ?? false) {
        if (middle) _cancelSettle();
        if (_dropTarget != under && middle) setState(() => _dropTarget = under);
        if (middle || _group(under) != _group(dragged)) return;
      }
    }
    if (_dropTarget != null) setState(() => _dropTarget = null);
    if (!widget.reorderEnabled) return;

    final target = slot.clamp(0, order.length - 1);
    if (_group(order[target]) != _group(dragged)) return; // another group's area
    if (target == from) {
      _cancelSettle();
      return;
    }
    if (widget.canDropOnto == null) {
      _moveTo(target);
    } else if (_pendingSlot != target) {
      _cancelSettle();
      _pendingSlot = target;
      _settle = Timer(const Duration(milliseconds: 220), () {
        _pendingSlot = null;
        if (mounted) _moveTo(target);
      });
    }
  }

  void _cancelSettle() {
    _settle?.cancel();
    _pendingSlot = null;
  }

  void _moveTo(int target) {
    final order = _order, dragged = _dragged;
    if (order == null || dragged == null) return;
    final from = order.indexOf(dragged);
    if (from < 0 || from == target) return;
    setState(() {
      order.removeAt(from);
      order.insert(target, dragged);
    });
  }

  void _onDragUpdate(DragUpdateDetails d) {
    _pointer = d.globalPosition;
    _updateTarget();
    // Scroll while the item is held near the top or bottom edge.
    final view = context.findRenderObject() as RenderBox?;
    if (view == null) return;
    final y = view.globalToLocal(d.globalPosition).dy;
    const edge = 64.0;
    final speed = y < edge
        ? -(edge - y) / 4
        : (y > view.size.height - edge ? (y - (view.size.height - edge)) / 4 : 0.0);
    _autoScroll?.cancel();
    if (speed == 0) return;
    _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!_scroll.hasClients) return;
      final p = _scroll.position;
      final next = (p.pixels + speed).clamp(p.minScrollExtent, p.maxScrollExtent);
      if (next == p.pixels) return;
      _scroll.jumpTo(next);
      _updateTarget();
    });
  }

  void _endDrag() {
    _autoScroll?.cancel();
    _cancelSettle();
    final order = _order, dragged = _dragged, onto = _dropTarget;
    final changed = onto == null && order != null && !_sameOrder(order, widget.items);
    setState(() {
      _order = null;
      _dragged = null;
      _dropTarget = null;
      _pointer = null;
    });
    if (onto != null && dragged != null) {
      widget.onDropOnto?.call(dragged, onto);
    } else if (changed) {
      widget.onReorder(order);
    }
  }

  bool _sameOrder(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (widget.idOf(a[i]) != widget.idOf(b[i])) return false;
    }
    return true;
  }

  // ---- zoom ----

  RenderBox? get _viewport => context.findRenderObject() as RenderBox?;

  /// Remembers which item is under [global] so it can be kept there.
  void _setAnchor(Offset global) {
    final view = _viewport;
    if (view == null || !_scroll.hasClients || widget.items.isEmpty) return;
    final local = view.globalToLocal(global);
    final pad = widget.padding;
    final y = _scroll.offset + local.dy - pad.top;
    final row = math.max(0, (y / (_cellH + widget.spacing)).floor());
    final col = ((local.dx - pad.left) / (_cellW + widget.spacing)).floor().clamp(0, _cols - 1);
    _anchor = _Anchor(
      index: (row * _cols + col).clamp(0, widget.items.length - 1),
      viewportY: local.dy,
      fraction: ((y - row * (_cellH + widget.spacing)) / _cellH).clamp(0.0, 1.0),
    );
  }

  /// Asks for one column fewer ([bigger]) or more. Returns false at the limit.
  bool _zoom(bool bigger, Offset focus) {
    final cb = widget.onColumnsChanged;
    if (cb == null) return false;
    final next = (_cols + (bigger ? -1 : 1)).clamp(1, 12);
    if (next == _cols) return false;
    _setAnchor(focus);
    cb(next);
    return true;
  }

  /// Visual scale at which the grid looks like it has one column fewer/more.
  double _stepUp() => _cols > 1 ? _cols / (_cols - 1) : 1.08;
  double _stepDown() => _cols < 12 ? _cols / (_cols + 1) : 1 / 1.08;

  /// A pinch reached [scale] (relative to the start of this step) around
  /// [focus]: grow/shrink live, and switch columns when the size matches.
  /// Returns true when the columns changed (the caller restarts the step).
  bool _pinchTo(double scale, Offset focus) {
    final view = _viewport;
    if (view != null) _focal = view.globalToLocal(focus);
    if (scale >= _stepUp() && _cols > 1) {
      _zoom(true, focus);
      setState(() => _liveScale = 1);
      return true;
    }
    if (scale <= _stepDown() && _cols < 12) {
      _zoom(false, focus);
      setState(() => _liveScale = 1);
      return true;
    }
    setState(() => _liveScale = scale.clamp(_stepDown(), _stepUp()));
    return false;
  }

  Offset get _touchCenter {
    final pts = _touches.values.take(2).toList();
    return (pts[0] + pts[1]) / 2;
  }

  double _touchSpread() {
    final pts = _touches.values.take(2).toList();
    return (pts[0] - pts[1]).distance;
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_touches.containsKey(e.pointer)) return;
    _touches[e.pointer] = e.position;
    final base = _pinchBase;
    if (_touches.length < 2 || base == null || base <= 0) return;
    if (_pinchTo(_touchSpread() / base, _touchCenter)) _pinchBase = _touchSpread();
  }

  void _onPointerSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !HardwareKeyboard.instance.isControlPressed) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (e) {
      final dy = (e as PointerScrollEvent).scrollDelta.dy;
      if (dy != 0) _zoom(dy < 0, e.position);
    });
  }

  Widget _zoomListener(Widget child) {
    if (widget.onColumnsChanged == null) return child;
    return Listener(
      // Catch pinches on empty space too, not only over items.
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (e.kind != PointerDeviceKind.touch) return;
        _touches[e.pointer] = e.position;
        if (_touches.length == 2) _pinchBase = _touchSpread();
      },
      onPointerMove: _onPointerMove,
      onPointerUp: (e) => _endTouch(e.pointer),
      onPointerCancel: (e) => _endTouch(e.pointer),
      onPointerSignal: _onPointerSignal,
      onPointerPanZoomStart: (_) {
        _panZooming = true;
        _panZoomBase = 1;
      },
      onPointerPanZoomUpdate: (e) {
        if (e.scale == 1) return;
        if (_pinchTo(e.scale / _panZoomBase, e.position)) _panZoomBase = e.scale;
      },
      onPointerPanZoomEnd: (_) => setState(() {
        _panZooming = false;
        _liveScale = 1;
      }),
      child: child,
    );
  }

  void _endTouch(int pointer) {
    if (_touches.remove(pointer) == null) return;
    if (_touches.length < 2) {
      _pinchBase = null;
      if (_liveScale != 1) setState(() => _liveScale = 1);
    }
  }

  /// After the columns changed: scroll so the anchored item is back under
  /// the fingers / mouse.
  void _restoreAnchor() {
    final a = _anchor;
    if (a == null) return;
    _anchor = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final row = a.index ~/ _cols;
      final y = widget.padding.top + row * (_cellH + widget.spacing) + a.fraction * _cellH - a.viewportY;
      final p = _scroll.position;
      _scroll.jumpTo(y.clamp(p.minScrollExtent, p.maxScrollExtent));
    });
  }

  // ---- build ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final pad = widget.padding;
        final usable = math.max(1.0, box.maxWidth - pad.horizontal);
        _cols =
            widget.columns ??
            math.max(1, ((usable + widget.spacing) / (widget.maxCrossAxisExtent + widget.spacing)).ceil());
        if (_anchor != null) _restoreAnchor();
        _cellW = (usable - widget.spacing * (_cols - 1)) / _cols;
        _cellH = _cellW / widget.childAspectRatio;
        final order = _order ?? widget.items;
        final rows = (order.length / _cols).ceil();
        final height = pad.vertical + rows * _cellH + math.max(0, rows - 1) * widget.spacing;
        final index = {for (var i = 0; i < order.length; i++) widget.idOf(order[i]): i};

        final scroll = SingleChildScrollView(
          controller: _scroll,
          physics: _physics,
          // Listener inside the scroll view so Ctrl+wheel is claimed before
          // the scroll view sees it.
          child: _zoomListener(
            SizedBox(
              key: _stackKey,
              width: box.maxWidth,
              height: math.max(height, box.maxHeight),
              child: Stack(
                children: [
                  // Children keep a fixed order (by the original list) so each
                  // keeps its state; only their positions animate.
                  for (final item in widget.items)
                    if (index[widget.idOf(item)] case final i?)
                      AnimatedPositioned(
                        key: ValueKey(widget.idOf(item)),
                        duration: Duration(milliseconds: _order == null ? 0 : 180),
                        curve: Curves.easeOutCubic,
                        left: _cellOrigin(i).dx,
                        top: _cellOrigin(i).dy,
                        width: _cellW,
                        height: _cellH,
                        child: _draggable(context, item),
                      ),
                ],
              ),
            ),
          ),
        );
        if (_liveScale == 1) return scroll;
        final f = _focal;
        return ClipRect(
          child: Transform(
            transform: Matrix4.identity()
              ..translateByDouble(f.dx, f.dy, 0, 1)
              ..scaleByDouble(_liveScale, _liveScale, 1, 1)
              ..translateByDouble(-f.dx, -f.dy, 0, 1),
            child: scroll,
          ),
        );
      },
    );
  }

  Widget _draggable(BuildContext context, T item) {
    final child = widget.itemBuilder(context, item, _dropTarget == item);
    if (!widget.dragEnabled) return child;
    return LongPressDraggable<T>(
      data: item,
      delay: const Duration(milliseconds: 350),
      onDragStarted: () => setState(() {
        _order = List.of(widget.items);
        _dragged = item;
      }),
      onDragUpdate: _onDragUpdate,
      onDragEnd: (_) => _endDrag(),
      onDraggableCanceled: (_, _) => _endDrag(),
      feedback: SizedBox(
        width: _cellW,
        height: _cellH,
        child: Material(
          type: MaterialType.transparency,
          child: Transform.scale(
            scale: 1.06,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 16, offset: Offset(0, 6))],
              ),
              child: IgnorePointer(child: widget.itemBuilder(context, item, false)),
            ),
          ),
        ),
      ),
      childWhenDragging: const SizedBox.shrink(),
      child: child,
    );
  }
}

class _Anchor {
  const _Anchor({required this.index, required this.viewportY, required this.fraction});
  final int index;
  final double viewportY;

  /// How far down the item the focus point was (0..1).
  final double fraction;
}

/// Scroll physics that ignore the user while [locked] (during a pinch, so
/// two fingers zoom without also scrolling).
class _LockablePhysics extends ScrollPhysics {
  const _LockablePhysics(this.locked, {super.parent});
  final bool Function() locked;

  @override
  _LockablePhysics applyTo(ScrollPhysics? ancestor) => _LockablePhysics(locked, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      locked() ? 0 : super.applyPhysicsToUserOffset(position, offset);

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) =>
      locked() ? null : super.createBallisticSimulation(position, velocity);
}
