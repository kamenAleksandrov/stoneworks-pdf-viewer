import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';

import '../settings.dart';
import 'reader_controller.dart';

/// Continuous vertical page view with zoom, links, search highlights.
class PdfView extends StatefulWidget {
  const PdfView({super.key, required this.controller, this.onToggleUi});

  final ReaderController controller;
  final VoidCallback? onToggleUi;

  @override
  State<PdfView> createState() => _PdfViewState();
}

class _PdfViewState extends State<PdfView> {
  ReaderController get c => widget.controller;

  // Pinch-zoom state (tracked from raw pointers so scrolling keeps working).
  final _pointers = <int, Offset>{};
  double? _pinchStartDist;
  double _pinchScale = 1;
  Offset _pinchFocal = Offset.zero;
  Offset? _doubleTapPos;

  // Mouse drag panning (desktop): the page follows the mouse, like a hand tool.
  int? _panPointer;
  Offset _panLast = Offset.zero;
  double _panMoved = 0;
  bool get _panning => _panPointer != null && _panMoved > kTouchSlop;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    settings.addListener(_changed);
  }

  @override
  void didUpdateWidget(PdfView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    settings.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  double _dist() {
    final v = _pointers.values.toList();
    return (v[0] - v[1]).distance;
  }

  Offset _mid() {
    final v = _pointers.values.toList();
    return (v[0] + v[1]) / 2;
  }

  void _onDown(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.mouse) {
      if (e.buttons & kBackMouseButton != 0) c.goBack();
      if (e.buttons & kForwardMouseButton != 0) c.goForward();
      // Not on the scrollbars (right and bottom edges): they drag themselves.
      final size = context.size ?? Size.infinite;
      final onScrollbar = e.localPosition.dx > size.width - 16 || e.localPosition.dy > size.height - 16;
      if (e.buttons & (kPrimaryMouseButton | kMiddleMouseButton) != 0 && !onScrollbar) {
        _panPointer = e.pointer;
        _panLast = e.position;
        _panMoved = 0;
      }
      return;
    }
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      _pinchStartDist = _dist();
      _pinchFocal = _mid();
      _pinchScale = 1;
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (e.pointer == _panPointer) {
      final d = e.position - _panLast;
      _panLast = e.position;
      final wasPanning = _panning;
      _panMoved += d.distance;
      if (_panning) {
        _scrollBy(c.hScroll, -d.dx);
        _scrollBy(c.vScroll, -d.dy);
        if (!wasPanning) setState(() {}); // grabbing cursor
      }
      return;
    }
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pinchStartDist != null && _pointers.length >= 2) {
      final s = _dist() / math.max(1, _pinchStartDist!);
      setState(() {
        _pinchScale = (c.zoom * s).clamp(ReaderController.minZoom, ReaderController.maxZoom) / c.zoom;
        _pinchFocal = _mid();
      });
    }
  }

  void _onUp(PointerEvent e) {
    if (e.pointer == _panPointer) {
      final wasPanning = _panning;
      _panPointer = null;
      if (wasPanning) setState(() {});
      return;
    }
    _pointers.remove(e.pointer);
    if (_pinchStartDist != null && _pointers.length < 2) {
      final scale = _pinchScale;
      final focal = _pinchFocal;
      setState(() {
        _pinchStartDist = null;
        _pinchScale = 1;
      });
      if ((scale - 1).abs() > 0.01) c.zoomBy(scale, focal: focal);
    }
  }

  static void _scrollBy(ScrollController s, double delta) {
    if (!s.hasClients || delta == 0) return;
    final pos = s.position;
    final to = (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (to != pos.pixels) pos.jumpTo(to);
  }

  void _onCtrlWheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    final keys = HardwareKeyboard.instance;
    if (!keys.isControlPressed && !keys.isMetaPressed) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (event) {
      final box = context.findRenderObject() as RenderBox?;
      final local = box?.globalToLocal(event.position) ?? event.localPosition;
      final dy = (event as PointerScrollEvent).scrollDelta.dy;
      c.zoomBy(dy < 0 ? 1.15 : 1 / 1.15, focal: local);
    });
  }

  void _onTapUp(TapUpDetails d) {
    if (d.kind == PointerDeviceKind.mouse) return; // desktop: clicks don't toggle UI
    final w = c.viewport.width;
    final x = d.localPosition.dx;
    if (x < w * 0.2) {
      c.scrollScreen(-0.85);
    } else if (x > w * 0.8) {
      c.scrollScreen(0.85);
    } else {
      widget.onToggleUi?.call();
    }
  }

  void _onDoubleTap() {
    final pos = _doubleTapPos ?? Offset(c.viewport.width / 2, c.viewport.height / 2);
    if (c.fit == FitMode.custom) {
      c.setFit(c.defaultFit);
    } else {
      c.zoomBy(2.2 / c.zoom, focal: pos);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: settings.canvasColor,
      child: LayoutBuilder(
        builder: (context, box) {
          c.setViewport(box.biggest);
          if (c.error != null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Could not open this PDF.\n\n${c.error}', textAlign: TextAlign.center),
              ),
            );
          }
          if (c.loading || c.pageCount == 0) {
            return const Center(child: CircularProgressIndicator());
          }
          final s = _pinchScale;
          final f = _pinchFocal;
          final transform = Matrix4.diagonal3Values(s, s, 1)..setTranslationRaw(f.dx * (1 - s), f.dy * (1 - s), 0);

          final list = ListView.builder(
            controller: c.vScroll,
            padding: const EdgeInsets.only(top: ReaderController.gap),
            itemCount: c.pageCount,
            cacheExtent: box.maxHeight * 0.75,
            itemExtentBuilder: (i, _) => i < c.pageCount ? c.extentOf(i) : null,
            itemBuilder: (context, i) => Listener(
              onPointerSignal: _onCtrlWheel,
              child: Padding(
                padding: const EdgeInsets.only(bottom: ReaderController.gap),
                child: Center(
                  child: PageTile(
                    key: ValueKey(i),
                    controller: c,
                    index: i,
                    width: c.pageWidthOf(i),
                    height: c.pageHeight(i),
                  ),
                ),
              ),
            ),
          );

          final scrollBehavior = ScrollConfiguration.of(
            context,
          ).copyWith(multitouchDragStrategy: MultitouchDragStrategy.averageBoundaryPointers, scrollbars: false);

          return Listener(
            onPointerDown: _onDown,
            onPointerMove: _onMove,
            onPointerUp: _onUp,
            onPointerCancel: _onUp,
            // Touchpad pinch (laptops).
            onPointerPanZoomStart: (e) => setState(() {
              _pinchStartDist = 1;
              _pinchScale = 1;
              _pinchFocal = e.localPosition;
            }),
            onPointerPanZoomUpdate: (e) {
              if (_pinchStartDist == null || (e.scale - 1).abs() < 0.01) return;
              setState(() {
                _pinchScale = (c.zoom * e.scale).clamp(ReaderController.minZoom, ReaderController.maxZoom) / c.zoom;
              });
            },
            onPointerPanZoomEnd: (e) {
              final scale = _pinchScale;
              setState(() {
                _pinchStartDist = null;
                _pinchScale = 1;
              });
              if ((scale - 1).abs() > 0.01) c.zoomBy(scale, focal: _pinchFocal);
            },
            child: MouseRegion(
              cursor: _panning ? SystemMouseCursors.grabbing : MouseCursor.defer,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTapUp: _onTapUp,
                onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
                onDoubleTap: _onDoubleTap,
                child: ClipRect(
                  child: Transform(
                    transform: transform,
                    child: ScrollConfiguration(
                      behavior: scrollBehavior,
                      child: Scrollbar(
                        controller: c.vScroll,
                        interactive: true,
                        thickness: 8,
                        notificationPredicate: (n) => n.depth == 1 && n.metrics.axis == Axis.vertical,
                        child: Scrollbar(
                          controller: c.hScroll,
                          // Zoomed wider than the window: keep the sideways bar
                          // visible so it's clear the page can be moved.
                          thumbVisibility: c.contentWidth > box.maxWidth + 1,
                          interactive: true,
                          thickness: 8,
                          notificationPredicate: (n) => n.depth == 0 && n.metrics.axis == Axis.horizontal,
                          child: SingleChildScrollView(
                            controller: c.hScroll,
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(width: c.contentWidth, height: box.maxHeight, child: list),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One page: renders itself at the right resolution and draws overlays.
class PageTile extends StatefulWidget {
  const PageTile({super.key, required this.controller, required this.index, required this.width, required this.height});

  final ReaderController controller;
  final int index;
  final double width;
  final double height;

  @override
  State<PageTile> createState() => _PageTileState();
}

class _PageTileState extends State<PageTile> {
  ui.Image? _image;
  Object? _imageKey;
  Object? _pendingKey;
  int _req = 0;
  List<PdfLink> _links = const [];

  ReaderController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _image = c.previewFor(widget.index);
    c.linksFor(widget.index).then((l) {
      if (mounted) setState(() => _links = l);
    });
  }

  @override
  void dispose() {
    _req++;
    _image?.dispose();
    super.dispose();
  }

  void _ensureRendered(double dpr) {
    // Cap the bitmap at ~12 MP; beyond that the GPU scales it up.
    var widthPx = (widget.width * dpr).round();
    final aspect = widget.height / math.max(1, widget.width);
    final maxW = math.sqrt(12e6 / math.max(0.1, aspect));
    widthPx = math.min(widthPx, maxW.floor());
    final crop = c.cropFor(widget.index);
    final key = (widthPx, settings.renderVersion, settings.active, crop);
    if (key == _imageKey || key == _pendingKey) return;
    _pendingKey = key;
    final req = ++_req;
    // Small delay so pages flung past quickly are never rendered.
    Future.delayed(const Duration(milliseconds: 40), () async {
      if (!mounted || req != _req) return;
      final img = await c.renderForDisplay(widget.index, widthPx, () => mounted && req == _req);
      if (!mounted || req != _req) {
        img?.dispose();
        return;
      }
      if (img == null) {
        _pendingKey = null;
        return;
      }
      c.rememberRender(widget.index, img);
      setState(() {
        _image?.dispose();
        _image = img;
        _imageKey = key;
        _pendingKey = null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    _ensureRendered(MediaQuery.devicePixelRatioOf(context));
    final w = widget.width, h = widget.height;
    final crop = c.cropFor(widget.index);
    Rect toLocal(Rect n) => Rect.fromLTRB(
      (n.left - crop.left) / crop.width * w,
      (n.top - crop.top) / crop.height * h,
      (n.right - crop.left) / crop.width * w,
      (n.bottom - crop.top) / crop.height * h,
    );

    final hitIdx = c.hitsByPage[widget.index] ?? const <int>[];
    final bookmarked = c.bookmarkOn(widget.index) != null;
    final scheme = Theme.of(context).colorScheme;

    return SizedBox(
      width: w,
      height: h,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: settings.pageBackground,
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 1))],
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_image != null)
              RawImage(image: _image, width: w, height: h, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
            if (hitIdx.isNotEmpty)
              CustomPaint(
                painter: _HighlightPainter(
                  rects: [
                    for (final i in hitIdx)
                      for (final r in c.hits[i].rects) (toLocal(r), i == c.hitIndex),
                  ],
                ),
              ),
            for (final link in _links)
              for (final r in link.rects)
                Positioned.fromRect(
                  rect: toLocal(c.normRect(widget.index, r)).inflate(2),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    // Only web links get a tooltip (shows where they lead).
                    child: link.url != null
                        ? Tooltip(
                            message: link.url.toString(),
                            waitDuration: const Duration(milliseconds: 800),
                            child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _openLink(link)),
                          )
                        : GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _openLink(link)),
                  ),
                ),
            if (bookmarked)
              Positioned(
                top: 0,
                right: 16,
                child: Icon(Icons.bookmark, color: scheme.primary, size: math.min(36, w * 0.08)),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openLink(PdfLink link) async {
    if (link.dest != null) {
      c.goToDest(link.dest);
    } else if (link.url != null) {
      await launchUrl(link.url!, mode: LaunchMode.externalApplication);
    }
  }
}

class _HighlightPainter extends CustomPainter {
  _HighlightPainter({required this.rects});
  final List<(Rect, bool)> rects;

  @override
  void paint(Canvas canvas, Size size) {
    final normal = Paint()..color = const Color(0x66FFC107);
    final current = Paint()..color = const Color(0x99FF6D00);
    for (final (r, isCurrent) in rects) {
      canvas.drawRRect(RRect.fromRectAndRadius(r.inflate(1.5), const Radius.circular(2)), isCurrent ? current : normal);
    }
  }

  @override
  bool shouldRepaint(_HighlightPainter old) => true;
}
