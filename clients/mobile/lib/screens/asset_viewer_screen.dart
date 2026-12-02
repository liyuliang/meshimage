import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../services/media_metadata.dart';
import '../services/transfer_manager.dart';
import '../theme/ios_theme.dart';
import '../widgets/asset_metadata_sheet.dart';
import '../widgets/cached_media_image.dart';

class AssetViewerScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final MediaAsset asset;

  const AssetViewerScreen({
    super.key,
    required this.api,
    required this.userId,
    required this.asset,
  });

  @override
  State<AssetViewerScreen> createState() => _AssetViewerScreenState();
}

class _AssetViewerScreenState extends State<AssetViewerScreen> {
  late MediaAsset _asset;
  bool _restoring = false;
  bool _mutated = false;
  bool _chromeVisible = true;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    _asset = widget.asset;
  }

  Future<void> _triggerRestore() async {
    setState(() => _restoring = true);
    try {
      final updated = await widget.api.requestRestore(assetId: _asset.id, actorId: widget.userId);
      setState(() {
        _asset = updated;
        _mutated = true;
        _statusMsg = '${IOSTheme.tr('已触发解冻', 'Restore requested')}: ${updated.restoreStatus}';
      });
    } catch (e) {
      setState(() => _statusMsg = '${IOSTheme.tr('解冻失败', 'Restore failed')}: $e');
    } finally {
      setState(() => _restoring = false);
    }
  }

  Future<void> _deleteAsset() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('确认删除', 'Delete')),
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
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _statusMsg = e.toString());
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
            _asset = fresh;
          });
        }
      } catch (_) {}
    }
    if (!mounted) return;
    await showAssetMetadataSheet(context, _asset);
  }

  @override
  Widget build(BuildContext context) {
    final variant = _asset.isArchivePendingRestore ? 'thumb_md' : 'original';
    final bottomInset = MediaQuery.of(context).padding.bottom;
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
                    if (_asset.displayTime.millisecondsSinceEpoch > 0)
                      Text(
                        formatAssetTimestamp(_asset.displayTime),
                        style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 11),
                      ),
                  ],
                ),
              )
            : null,
        child: GestureDetector(
          onTap: () => setState(() => _chromeVisible = !_chromeVisible),
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) < -300) {
              _openInfoSheet();
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: Hero(
                  tag: 'asset-${_asset.id}',
                  child: InteractiveViewer(
                    minScale: 1.0,
                    maxScale: 5.0,
                    child: CachedMediaImage(
                      cacheKey: '${widget.api.baseUrl}_asset_${_asset.id}_$variant',
                      url: widget.api.mediaUrl(_asset.id, variant: variant),
                      headers: widget.api.authHeaders(),
                      fit: BoxFit.contain,
                      errorBuilder: (_) => const Icon(
                        CupertinoIcons.photo,
                        color: CupertinoColors.systemGrey,
                        size: 64,
                      ),
                    ),
                  ),
                ),
              ),
              if (_chromeVisible && _asset.isLivePhoto)
                Positioned(
                  top: 108,
                  left: 16,
                  child: IOSTheme.frostedPill(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(CupertinoIcons.circle_grid_hex, color: CupertinoColors.white, size: 14),
                        const SizedBox(width: 6),
                        Text(IOSTheme.tr('实况', 'LIVE'), style: const TextStyle(color: CupertinoColors.white, fontSize: 12)),
                      ],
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
                          IOSTheme.tr('原图已归档', 'Archived (Preview)'),
                          style: const TextStyle(color: CupertinoColors.white, fontSize: 13),
                        ),
                        const SizedBox(height: 10),
                        CupertinoButton.filled(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                          onPressed: _restoring ? null : _triggerRestore,
                          child: _restoring
                              ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                              : Text(IOSTheme.tr('解冻原图', 'Restore')),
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
                              if (mounted) {
                                setState(() => _statusMsg = IOSTheme.tr('已加入传输队列（支持断点续传）', 'Added to Transfers'));
                              }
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
                  bottom: bottomInset + 84,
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
