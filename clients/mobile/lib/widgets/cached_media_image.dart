import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/cupertino.dart';
import '../services/media_cache.dart';
import '../theme/ios_theme.dart';

/// Displays an authenticated network image backed by MediaCacheService disk cache.
/// Automatically retries failed loads up to [maxRetries] times with exponential backoff.
class CachedMediaImage extends StatefulWidget {
  final String cacheKey;
  final String url;
  final Map<String, String>? headers;
  final BoxFit fit;
  final Widget Function(BuildContext context)? errorBuilder;
  final int maxRetries;
  final int refreshRevision;
  final Future<Uint8List?> Function()? customLoader;

  const CachedMediaImage({
    super.key,
    required this.cacheKey,
    required this.url,
    this.headers,
    this.fit = BoxFit.cover,
    this.errorBuilder,
    this.maxRetries = 2,
    this.refreshRevision = 0,
    this.customLoader,
  });

  @override
  State<CachedMediaImage> createState() => _CachedMediaImageState();
}

class _CachedMediaImageState extends State<CachedMediaImage> {
  Uint8List? _bytes;
  bool _failed = false;
  int _retryCount = 0;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CachedMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey || oldWidget.url != widget.url) {
      _retryTimer?.cancel();
      _bytes = null;
      _failed = false;
      _retryCount = 0;
      _load();
    } else if (_failed &&
        (oldWidget.refreshRevision != widget.refreshRevision ||
            (oldWidget.customLoader == null) != (widget.customLoader == null))) {
      // Parent triggered refresh (e.g. pull-to-refresh) or loader changed while in failed state:
      // reset retries and recover from transient errors.
      _retryTimer?.cancel();
      _failed = false;
      _retryCount = 0;
      _load(evictFirst: true);
    }
  }

  Future<void> _load({bool evictFirst = false}) async {
    try {
      if (evictFirst) {
        await MediaCacheService.instance.evict(widget.cacheKey);
      }
      final data = widget.customLoader != null
          ? await widget.customLoader!()
          : await MediaCacheService.instance.getOrFetch(
              widget.cacheKey,
              widget.url,
              headers: widget.headers,
            );
      if (!mounted) return;
      if (data == null || data.isEmpty) {
        _onLoadFailed();
      } else {
        setState(() {
          _bytes = data;
          _failed = false;
          _retryCount = 0;
        });
      }
    } catch (_) {
      if (!mounted) return;
      _onLoadFailed();
    }
  }

  void _onLoadFailed() {
    if (_retryCount < widget.maxRetries) {
      _retryCount++;
      final delay = Duration(seconds: _retryCount * 2); // 2s, 4s
      _retryTimer?.cancel();
      _retryTimer = Timer(delay, () {
        if (mounted) _load(evictFirst: true);
      });
      // Show loading state during retry wait
      setState(() {
        _failed = false;
        _bytes = null;
      });
    } else {
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      if (widget.errorBuilder != null) {
        return widget.errorBuilder!(context);
      }
      return GestureDetector(
        onTap: () {
          // Tap to retry on failed thumbnails
          _retryCount = 0;
          _failed = false;
          _load(evictFirst: true);
        },
        child: Container(
          color: IOSTheme.bgElev,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(CupertinoIcons.arrow_clockwise, color: IOSTheme.textFaint, size: 18),
              const SizedBox(height: 4),
              Text('点击重试', style: TextStyle(color: IOSTheme.textFaint, fontSize: 10)),
            ],
          ),
        ),
      );
    }
    if (_bytes == null) {
      return Container(
        color: IOSTheme.bgElev,
        child: const Center(child: CupertinoActivityIndicator(radius: 10)),
      );
    }
    return Image.memory(
      _bytes!,
      fit: widget.fit,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) {
        unawaited(MediaCacheService.instance.evict(widget.cacheKey));
        if (widget.errorBuilder != null) return widget.errorBuilder!(context);
        return Container(
          color: IOSTheme.bgElev,
          child: Icon(CupertinoIcons.photo, color: IOSTheme.textFaint),
        );
      },
    );
  }
}
