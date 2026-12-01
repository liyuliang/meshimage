import 'dart:typed_data';
import 'package:flutter/cupertino.dart';
import '../services/media_cache.dart';
import '../theme/ios_theme.dart';

/// Displays an authenticated network image backed by MediaCacheService disk cache.
class CachedMediaImage extends StatefulWidget {
  final String cacheKey;
  final String url;
  final Map<String, String>? headers;
  final BoxFit fit;
  final Widget Function(BuildContext context)? errorBuilder;

  const CachedMediaImage({
    super.key,
    required this.cacheKey,
    required this.url,
    this.headers,
    this.fit = BoxFit.cover,
    this.errorBuilder,
  });

  @override
  State<CachedMediaImage> createState() => _CachedMediaImageState();
}

class _CachedMediaImageState extends State<CachedMediaImage> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CachedMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey || oldWidget.url != widget.url) {
      _bytes = null;
      _failed = false;
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final data = await MediaCacheService.instance.getOrFetch(
        widget.cacheKey,
        widget.url,
        headers: widget.headers,
      );
      if (!mounted) return;
      setState(() {
        _bytes = data;
        _failed = data == null || data.isEmpty;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      if (widget.errorBuilder != null) {
        return widget.errorBuilder!(context);
      }
      return Container(
        color: IOSTheme.bgElev,
        child: Icon(CupertinoIcons.photo, color: IOSTheme.textFaint),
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
        if (widget.errorBuilder != null) return widget.errorBuilder!(context);
        return Container(
          color: IOSTheme.bgElev,
          child: Icon(CupertinoIcons.photo, color: IOSTheme.textFaint),
        );
      },
    );
  }
}
