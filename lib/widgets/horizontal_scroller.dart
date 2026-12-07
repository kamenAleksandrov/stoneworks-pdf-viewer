import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Makes a horizontal list usable with a mouse: the wheel scrolls it
/// sideways, it can be dragged with the mouse, and on desktop ‹ › buttons
/// appear at the ends whenever it doesn't all fit.
class HorizontalScroller extends StatefulWidget {
  const HorizontalScroller({super.key, required this.builder});

  /// Builds the horizontal scroll view; it must use [controller].
  final Widget Function(BuildContext context, ScrollController controller) builder;

  @override
  State<HorizontalScroller> createState() => _HorizontalScrollerState();
}

class _HorizontalScrollerState extends State<HorizontalScroller> {
  final _controller = ScrollController();
  bool _canLeft = false, _canRight = false;

  static final _desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _update();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _update() {
    if (!_controller.hasClients) return;
    final p = _controller.position;
    final left = p.pixels > p.minScrollExtent + 1;
    final right = p.pixels < p.maxScrollExtent - 1;
    if (left != _canLeft || right != _canRight) {
      setState(() {
        _canLeft = left;
        _canRight = right;
      });
    }
  }

  void _page(int direction) {
    if (!_controller.hasClients) return;
    final p = _controller.position;
    final target = (p.pixels + direction * p.viewportDimension * 0.7).clamp(p.minScrollExtent, p.maxScrollExtent);
    _controller.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic);
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !_controller.hasClients) return;
    // A plain mouse wheel only scrolls vertically: turn that into sideways.
    final delta = e.scrollDelta.dx != 0 ? e.scrollDelta.dx : e.scrollDelta.dy;
    if (delta == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final p = _controller.position;
      _controller.jumpTo((p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent));
    });
  }

  /// Arrow floating over one end of the list, on a fade, so showing or
  /// hiding it never moves the list (that would upset dragging).
  Widget _arrow(IconData icon, int direction) {
    final bg = Theme.of(context).colorScheme.surface;
    final left = direction < 0;
    return Positioned(
      left: left ? 0 : null,
      right: left ? null : 0,
      top: 0,
      bottom: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: left ? Alignment.centerLeft : Alignment.centerRight,
            end: left ? Alignment.centerRight : Alignment.centerLeft,
            colors: [bg, bg, bg.withValues(alpha: 0)],
            stops: const [0, 0.6, 1],
          ),
        ),
        child: Padding(
          padding: EdgeInsets.only(left: left ? 0 : 16, right: left ? 16 : 0),
          child: IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 20,
            tooltip: left ? 'Scroll left' : 'Scroll right',
            icon: Icon(icon),
            onPressed: () => _page(direction),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(
      context,
    ).copyWith(dragDevices: {...PointerDeviceKind.values}, scrollbars: false);
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          // Size changes (window resized, chips added) can change what fits.
          onNotification: (_) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _update();
            });
            return false;
          },
          child: Listener(
            onPointerSignal: _onSignal,
            child: ScrollConfiguration(behavior: behavior, child: widget.builder(context, _controller)),
          ),
        ),
        if (_desktop && _canLeft) _arrow(Icons.chevron_left, -1),
        if (_desktop && _canRight) _arrow(Icons.chevron_right, 1),
      ],
    );
  }
}
