import 'package:flutter/cupertino.dart';
import '../theme/ios_theme.dart';

/// Wraps a scrollable [child] driven by [controller] with a right-edge
/// directly-draggable fast scrollbar and an optional floating label bubble.
class FastDraggableScrollbar extends StatefulWidget {
  final ScrollController controller;
  final Widget child;
  final String Function(double fraction)? labelBuilder;

  const FastDraggableScrollbar({
    super.key,
    required this.controller,
    required this.child,
    this.labelBuilder,
  });

  @override
  State<FastDraggableScrollbar> createState() => _FastDraggableScrollbarState();
}

class _FastDraggableScrollbarState extends State<FastDraggableScrollbar> {
  bool _dragging = false;
  double _fraction = 0.0;
  bool _scrollable = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncFromController);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncFromController());
  }

  @override
  void didUpdateWidget(covariant FastDraggableScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    super.dispose();
  }

  void _syncFromController() {
    if (!mounted || !widget.controller.hasClients) return;
    final pos = widget.controller.position;
    final max = pos.maxScrollExtent;
    final canScroll = max > 24;
    final nextFrac = max > 0 ? (pos.pixels / max).clamp(0.0, 1.0) : 0.0;
    if (canScroll != _scrollable || (!_dragging && (nextFrac - _fraction).abs() > 0.004)) {
      setState(() {
        _scrollable = canScroll;
        if (!_dragging) _fraction = nextFrac;
      });
    }
  }

  void _jumpToLocalY(double localY, double railHeight) {
    if (!widget.controller.hasClients) return;
    final pos = widget.controller.position;
    final max = pos.maxScrollExtent;
    if (max <= 0 || railHeight <= 1) return;
    final frac = (localY / railHeight).clamp(0.0, 1.0);
    setState(() => _fraction = frac);
    widget.controller.jumpTo((frac * max).clamp(0.0, max));
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final railHeight = (constraints.maxHeight - 24).clamp(1.0, double.infinity);
        final thumbTop = 12 + _fraction * (railHeight - 40).clamp(1.0, double.infinity);
        final label = _dragging && widget.labelBuilder != null ? widget.labelBuilder!(_fraction) : '';

        return Stack(
          children: [
            widget.child,
            if (_scrollable && constraints.maxHeight > 100)
              Positioned(
                top: 12,
                bottom: 12,
                right: 2,
                width: 28,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragStart: (d) {
                    setState(() => _dragging = true);
                    _jumpToLocalY(d.localPosition.dy, railHeight);
                  },
                  onVerticalDragUpdate: (d) {
                    _jumpToLocalY(d.localPosition.dy, railHeight);
                  },
                  onVerticalDragEnd: (_) => setState(() => _dragging = false),
                  onVerticalDragCancel: () => setState(() => _dragging = false),
                  onTapDown: (d) {
                    setState(() => _dragging = true);
                    _jumpToLocalY(d.localPosition.dy, railHeight);
                  },
                  onTapUp: (_) => setState(() => _dragging = false),
                  child: Stack(
                    children: [
                      Positioned(
                        top: _fraction * (railHeight - 40).clamp(1.0, double.infinity),
                        right: 2,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 90),
                          width: _dragging ? 8 : 5,
                          height: 40,
                          decoration: BoxDecoration(
                            color: _dragging ? IOSTheme.accentBlue : IOSTheme.textDim.withOpacity(0.55),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_dragging && label.isNotEmpty)
              Positioned(
                top: thumbTop,
                right: 34,
                child: IgnorePointer(
                  child: IOSTheme.frostedPill(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: IOSTheme.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
