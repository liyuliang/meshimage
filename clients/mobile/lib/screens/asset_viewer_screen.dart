import 'package:flutter/cupertino.dart';
import 'package:video_player/video_player.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../services/media_metadata.dart';
import '../services/transfer_manager.dart';
import '../services/video_thumb_service.dart';
import '../theme/ios_theme.dart';
import '../widgets/asset_metadata_sheet.dart';
import '../widgets/cached_media_image.dart';

class AssetViewerScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final MediaAsset asset;
  final List<MediaAsset>? assets;
  final int initialIndex;

  const AssetViewerScreen({
    super.key,
    required this.api,
    required this.userId,
    required this.asset,
    this.assets,
    this.initialIndex = 0,
  });

  @override
  State<AssetViewerScreen> createState() => _AssetViewerScreenState();
}

class _AssetViewerScreenState extends State<AssetViewerScreen> {
  static const List<double> _speedSteps = [0.5, 1.0, 1.25, 1.5, 2.0];

  late List<MediaAsset> _items;
  late int _currentIndex;
  late PageController _pageCtrl;
  final TransformationController _zoomCtrl = TransformationController();
  bool _isZoomed = false;

  bool _restoring = false;
  bool _mutated = false;
  bool _chromeVisible = true;
  String? _statusMsg;

  VideoPlayerController? _videoCtrl;
  bool _videoReady = false;
  String? _videoError;
  double _playbackSpeed = 1.0;
  bool _livePlaying = false;

  MediaAsset get _asset => _items[_currentIndex];
  bool get _isVideo => _asset.mediaType.toLowerCase() == 'video';

  @override
  void initState() {
    super.initState();
    _items = (widget.assets != null && widget.assets!.isNotEmpty)
        ? List<MediaAsset>.from(widget.assets!)
        : <MediaAsset>[widget.asset];
    var idx = widget.initialIndex.clamp(0, _items.length - 1);
    if (_items[idx].id != widget.asset.id) {
      final found = _items.indexWhere((a) => a.id == widget.asset.id);
      if (found >= 0) idx = found;
    }
    _currentIndex = idx;
    _pageCtrl = PageController(initialPage: _currentIndex);
    _zoomCtrl.addListener(_onZoomChanged);
    if (_isVideo && !_asset.isArchivePendingRestore) {
      _initVideo();
    }
  }

  @override
  void dispose() {
    _zoomCtrl.removeListener(_onZoomChanged);
    _zoomCtrl.dispose();
    _pageCtrl.dispose();
    _videoCtrl?.removeListener(_onVideoTick);
    _videoCtrl?.dispose();
    super.dispose();
  }

  void _onZoomChanged() {
    final zoomed = _zoomCtrl.value.getMaxScaleOnAxis() > 1.05;
    if (zoomed != _isZoomed && mounted) {
      setState(() => _isZoomed = zoomed);
    }
  }

  void _toggleDoubleTapZoom() {
    if (_isZoomed) {
      _zoomCtrl.value = Matrix4.identity();
    } else {
      _zoomCtrl.value = Matrix4.identity()..scale(2.5);
    }
  }

  void _onVideoTick() {
    if (mounted) setState(() {});
  }

  Future<void> _disposeVideo() async {
    final prev = _videoCtrl;
    _videoCtrl = null;
    prev?.removeListener(_onVideoTick);
    await prev?.dispose();
  }

  Future<void> _initVideo({String variant = 'original', bool applySpeed = true}) async {
    final targetId = _asset.id;
    await _disposeVideo();
    if (!mounted || _asset.id != targetId) return;
    setState(() {
      _videoReady = false;
      _videoError = null;
    });
    try {
      final ctrl = VideoPlayerController.networkUrl(
        Uri.parse(widget.api.mediaUrl(_asset.id, variant: variant)),
        httpHeaders: widget.api.authHeaders(),
      );
      await ctrl.initialize();
      if (!mounted || _asset.id != targetId || (variant == 'motion' && !_livePlaying)) {
        await ctrl.dispose();
        return;
      }
      ctrl.addListener(_onVideoTick);
      await ctrl.setLooping(true);
      await ctrl.play();
      if (applySpeed) {
        try {
          await ctrl.setPlaybackSpeed(_playbackSpeed);
        } catch (_) {}
      }
      if (!mounted || _asset.id != targetId || (variant == 'motion' && !_livePlaying)) {
        ctrl.removeListener(_onVideoTick);
        await ctrl.dispose();
        return;
      }
      setState(() {
        _videoCtrl = ctrl;
        _videoReady = true;
      });
    } catch (e) {
      if (mounted && _asset.id == targetId) {
        if (variant == 'motion') {
          setState(() {
            _livePlaying = false;
            _videoReady = false;
          });
          _flashStatus(IOSTheme.tr('实况加载失败', 'Live video failed'));
        } else {
          setState(() => _videoError = e.toString());
        }
      }
    }
  }

  Future<void> _setLivePlaying(bool active) async {
    if (!_asset.isLivePhoto || _asset.isArchivePendingRestore) return;
    if (!active) {
      if (!_livePlaying && _videoCtrl == null) return;
      setState(() {
        _livePlaying = false;
        _videoReady = false;
        _videoError = null;
      });
      await _disposeVideo();
      return;
    }
    if (_livePlaying) return;
    setState(() => _livePlaying = true);
    await _initVideo(variant: 'motion', applySpeed: false);
  }

  Future<void> _cyclePlaybackSpeed() async {
    final idx = _speedSteps.indexOf(_playbackSpeed);
    final next = _speedSteps[(idx + 1) % _speedSteps.length];
    setState(() => _playbackSpeed = next);
    try {
      await _videoCtrl?.setPlaybackSpeed(next);
    } catch (_) {}
  }

  String _speedLabel(double speed) {
    return speed == speed.roundToDouble() ? '${speed.toInt()}x' : '${speed}x';
  }

  Future<void> _onPageChanged(int index) async {
    if (index < 0 || index >= _items.length || index == _currentIndex) return;
    _zoomCtrl.value = Matrix4.identity();
    await _disposeVideo();
    if (!mounted) return;
    setState(() {
      _currentIndex = index;
      _isZoomed = false;
      _livePlaying = false;
      _statusMsg = null;
      _videoReady = false;
      _videoError = null;
    });
    if (_isVideo && !_asset.isArchivePendingRestore) {
      _initVideo();
    }
  }

  void _flashStatus(String msg) {
    if (!mounted) return;
    setState(() => _statusMsg = msg);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _statusMsg == msg) {
        setState(() => _statusMsg = null);
      }
    });
  }

  String _fmtPos(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _triggerRestore() async {
    setState(() => _restoring = true);
    try {
      final updated = await widget.api.requestRestore(assetId: _asset.id, actorId: widget.userId);
      setState(() {
        _items[_currentIndex] = updated;
        _mutated = true;
      });
      _flashStatus('${IOSTheme.tr('已解冻', 'Restoring')}: ${updated.restoreStatus}');
    } catch (e) {
      _flashStatus('${IOSTheme.tr('失败', 'Failed')}: $e');
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _deleteAsset() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('删除文件', 'Delete')),
        content: Text(_asset.originalFilename),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: Text(IOSTheme.tr('删除', 'Delete')),
            onPressed: () => Navigator.of(dlgCtx).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.api.deleteAssets(actorId: widget.userId, assetIds: [_asset.id]);
      await MediaCacheService.instance.clearCache();
      await _disposeVideo();
      if (!mounted) return;
      _items.removeAt(_currentIndex);
      _mutated = true;
      if (_items.isEmpty) {
        Navigator.of(context).pop(true);
        return;
      }
      final nextIdx = _currentIndex.clamp(0, _items.length - 1);
      setState(() {
        _currentIndex = nextIdx;
        _livePlaying = false;
        _videoReady = false;
        _videoError = null;
      });
      _pageCtrl.jumpToPage(nextIdx);
      if (_isVideo && !_asset.isArchivePendingRestore) {
        _initVideo();
      }
    } catch (e) {
      _flashStatus(e.toString());
    }
  }

  Future<void> _openInfoSheet() async {
    if (!_asset.hasLocation || !_asset.hasCoordinates) {
      try {
        final fresh = await widget.api.getAsset(_asset.id);
        if (mounted) {
          setState(() {
            if (fresh.hasLocation || fresh.hasCoordinates) {
              _mutated = true;
            }
            _items[_currentIndex] = fresh;
          });
        }
      } catch (_) {}
    }
    if (!mounted) return;
    await showAssetMetadataSheet(context, _asset);
  }

  Widget _buildVideoBody() {
    final ctrl = _videoCtrl;
    if (_videoError != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(CupertinoIcons.play_circle, color: CupertinoColors.systemGrey, size: 56),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              IOSTheme.tr('播放失败', 'Playback failed'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 13),
            ),
          ),
          const SizedBox(height: 12),
          CupertinoButton.filled(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            onPressed: _initVideo,
            child: Text(IOSTheme.tr('重试', 'Retry')),
          ),
        ],
      );
    }
    if (!_videoReady || ctrl == null) {
      return Stack(
        alignment: Alignment.center,
        children: [
          CachedMediaImage(
            cacheKey: _asset.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_md'),
            url: widget.api.mediaUrl(_asset.id, variant: 'thumb_md'),
            headers: widget.api.authHeaders(),
            fit: BoxFit.contain,
            customLoader: (_isVideo && _asset.thumbSmHash.isEmpty && _asset.thumbMdHash.isEmpty)
                ? () => VideoThumbnailService.instance.getOrExtract(
                      api: widget.api,
                      userId: widget.userId,
                      asset: _asset,
                    )
                : null,
            errorBuilder: (_) => const SizedBox.shrink(),
          ),
          const CupertinoActivityIndicator(color: CupertinoColors.white, radius: 14),
        ],
      );
    }
    final ratio = ctrl.value.aspectRatio > 0 ? ctrl.value.aspectRatio : 16 / 9;
    return GestureDetector(
      onTap: () {
        if (ctrl.value.isPlaying) {
          ctrl.pause();
        } else {
          ctrl.play();
        }
      },
      child: Stack(
        alignment: Alignment.center,
        children: [
          AspectRatio(
            aspectRatio: ratio,
            child: VideoPlayer(ctrl),
          ),
          if (!ctrl.value.isPlaying)
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: CupertinoColors.black.withOpacity(0.55),
                border: Border.all(color: CupertinoColors.white.withOpacity(0.5), width: 1.5),
              ),
              child: const Icon(CupertinoIcons.play_fill, color: CupertinoColors.white, size: 28),
            ),
        ],
      ),
    );
  }

  Widget _buildImageSlide(MediaAsset item, int idx) {
    final isVid = item.mediaType.toLowerCase() == 'video';
    final variant = (isVid || item.isArchivePendingRestore) ? 'thumb_md' : 'original';
    final isCurrent = idx == _currentIndex;
    final img = CachedMediaImage(
      cacheKey: variant == 'thumb_md'
          ? item.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_md')
          : '${widget.api.baseUrl}_asset_${item.id}_$variant',
      url: widget.api.mediaUrl(item.id, variant: variant),
      headers: widget.api.authHeaders(),
      fit: BoxFit.contain,
      customLoader: (isVid && item.thumbSmHash.isEmpty && item.thumbMdHash.isEmpty)
          ? () => VideoThumbnailService.instance.getOrExtract(
                api: widget.api,
                userId: widget.userId,
                asset: item,
              )
          : null,
      errorBuilder: (_) => Icon(
        isVid ? CupertinoIcons.play_circle : CupertinoIcons.photo,
        color: CupertinoColors.systemGrey,
        size: 64,
      ),
    );
    final showMotion = isCurrent && _livePlaying && item.isLivePhoto && _videoReady && _videoCtrl != null;
    final Widget mediaWidget;
    if (showMotion) {
      final ratio = _videoCtrl!.value.aspectRatio > 0 ? _videoCtrl!.value.aspectRatio : 1.0;
      mediaWidget = AspectRatio(
        aspectRatio: ratio,
        child: VideoPlayer(_videoCtrl!),
      );
    } else {
      mediaWidget = InteractiveViewer(
        transformationController: isCurrent ? _zoomCtrl : null,
        panEnabled: isCurrent && _isZoomed,
        minScale: 1.0,
        maxScale: 5.0,
        child: img,
      );
    }
    return GestureDetector(
      onDoubleTap: isCurrent && !showMotion ? _toggleDoubleTapZoom : null,
      onLongPressStart: (isCurrent && item.isLivePhoto && !item.isArchivePendingRestore)
          ? (_) => _setLivePlaying(true)
          : null,
      onLongPressEnd: (isCurrent && item.isLivePhoto && !item.isArchivePendingRestore)
          ? (_) => _setLivePlaying(false)
          : null,
      child: Center(
        child: isCurrent ? Hero(tag: 'asset-${item.id}', child: mediaWidget) : mediaWidget,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final subtitleParts = <String>[
      if (_items.length > 1) '${_currentIndex + 1}/${_items.length}',
      if (_asset.displayTime.millisecondsSinceEpoch > 0) formatAssetTimestamp(_asset.displayTime),
    ];

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_mutated);
        }
      },
      child: CupertinoPageScaffold(
        backgroundColor: CupertinoColors.black,
        navigationBar: _chromeVisible
            ? CupertinoNavigationBar(
                backgroundColor: CupertinoColors.black.withOpacity(0.55),
                border: null,
                leading: CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.of(context).pop(_mutated),
                  child: const Icon(CupertinoIcons.back, color: CupertinoColors.white),
                ),
                middle: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _asset.originalFilename,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    if (subtitleParts.isNotEmpty)
                      Text(
                        subtitleParts.join(' · '),
                        style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 11),
                      ),
                  ],
                ),
              )
            : null,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => setState(() => _chromeVisible = !_chromeVisible),
          child: Stack(
            fit: StackFit.expand,
            children: [
              PageView.builder(
                scrollDirection: Axis.vertical,
                controller: _pageCtrl,
                physics: _isZoomed ? const NeverScrollableScrollPhysics() : const BouncingScrollPhysics(),
                itemCount: _items.length,
                onPageChanged: _onPageChanged,
                itemBuilder: (context, idx) {
                  final item = _items[idx];
                  final isVid = item.mediaType.toLowerCase() == 'video';
                  if (idx == _currentIndex && isVid && !item.isArchivePendingRestore) {
                    return Center(child: _buildVideoBody());
                  }
                  return _buildImageSlide(item, idx);
                },
              ),
              if (_chromeVisible && _asset.isLivePhoto)
                Positioned(
                  top: 108,
                  left: 16,
                  child: GestureDetector(
                    onTap: _asset.isArchivePendingRestore ? null : () => _setLivePlaying(!_livePlaying),
                    child: IOSTheme.frostedPill(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_livePlaying && !_videoReady)
                            const CupertinoActivityIndicator(color: CupertinoColors.white, radius: 6)
                          else
                            Icon(
                              CupertinoIcons.circle_grid_hex,
                              color: _livePlaying ? IOSTheme.accentBlue : CupertinoColors.white,
                              size: 14,
                            ),
                          const SizedBox(width: 6),
                          Text(
                            _livePlaying
                                ? IOSTheme.tr('实况中', 'LIVE ●')
                                : IOSTheme.tr('实况', 'LIVE'),
                            style: TextStyle(
                              color: _livePlaying ? IOSTheme.accentBlue : CupertinoColors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_chromeVisible && _asset.isArchivePendingRestore)
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: bottomInset + 92,
                  child: IOSTheme.frostedPill(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          IOSTheme.tr('已归档', 'Archived'),
                          style: const TextStyle(color: CupertinoColors.white, fontSize: 13),
                        ),
                        const SizedBox(height: 10),
                        CupertinoButton.filled(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                          onPressed: _restoring ? null : _triggerRestore,
                          child: _restoring
                              ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                              : Text(IOSTheme.tr('解冻', 'Restore')),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_chromeVisible && _isVideo && _videoReady && _videoCtrl != null)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: bottomInset + 84,
                  child: IOSTheme.frostedPill(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: Row(
                      children: [
                        GestureDetector(
                          onTap: () {
                            final c = _videoCtrl;
                            if (c == null) return;
                            if (c.value.isPlaying) {
                              c.pause();
                            } else {
                              c.play();
                            }
                          },
                          child: Icon(
                            _videoCtrl!.value.isPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
                            color: CupertinoColors.white,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _fmtPos(_videoCtrl!.value.position),
                          style: const TextStyle(color: CupertinoColors.white, fontSize: 11),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: VideoProgressIndicator(
                            _videoCtrl!,
                            allowScrubbing: true,
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            colors: const VideoProgressColors(
                              playedColor: IOSTheme.accentBlue,
                              bufferedColor: Color(0x66FFFFFF),
                              backgroundColor: Color(0x33FFFFFF),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _fmtPos(_videoCtrl!.value.duration),
                          style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 11),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: _cyclePlaybackSpeed,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: _playbackSpeed == 1.0
                                  ? CupertinoColors.white.withOpacity(0.14)
                                  : IOSTheme.accentBlue,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              _speedLabel(_playbackSpeed),
                              style: const TextStyle(
                                color: CupertinoColors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (_chromeVisible)
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: bottomInset + 20,
                  child: Center(
                    child: IOSTheme.frostedPill(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            minSize: 32,
                            onPressed: _openInfoSheet,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(CupertinoIcons.info_circle, color: CupertinoColors.white, size: 20),
                                const SizedBox(height: 2),
                                Text(IOSTheme.tr('详情', 'Info'), style: const TextStyle(color: CupertinoColors.white, fontSize: 10)),
                              ],
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            minSize: 32,
                            onPressed: () async {
                              await TransferManager.instance.enqueueDownload(api: widget.api, asset: _asset);
                              _flashStatus(IOSTheme.tr('已加入下载', 'Queued'));
                            },
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(CupertinoIcons.arrow_down_to_line, color: CupertinoColors.white, size: 20),
                                const SizedBox(height: 2),
                                Text(IOSTheme.tr('下载', 'Save'), style: const TextStyle(color: CupertinoColors.white, fontSize: 10)),
                              ],
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            minSize: 32,
                            onPressed: _deleteAsset,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(CupertinoIcons.delete, color: IOSTheme.dangerRed, size: 20),
                                const SizedBox(height: 2),
                                Text(IOSTheme.tr('删除', 'Delete'), style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 10)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_statusMsg != null)
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: bottomInset + (_isVideo && _videoReady ? 132 : 84),
                  child: Center(
                    child: IOSTheme.frostedPill(
                      child: Text(_statusMsg!, style: const TextStyle(color: CupertinoColors.systemYellow, fontSize: 12)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
