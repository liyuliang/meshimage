import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../services/media_metadata.dart';
import '../theme/ios_theme.dart';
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

  Future<void> _renameAsset() async {
    final ctrl = TextEditingController(text: _asset.originalFilename);
    final newName = await showCupertinoDialog<String>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('重命名', 'Rename')),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: ctrl,
            autofocus: true,
            placeholder: IOSTheme.tr('文件名', 'Filename'),
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: Text(IOSTheme.tr('保存', 'Save')),
            onPressed: () => Navigator.of(dlgCtx).pop(ctrl.text.trim()),
          ),
        ],
      ),
    );
    if (newName == null || newName.isEmpty || newName == _asset.originalFilename) return;
    try {
      final updated = await widget.api.updateAsset(
        assetId: _asset.id,
        actorId: widget.userId,
        originalFilename: newName,
      );
      if (!mounted) return;
      setState(() {
        _asset = updated;
        _mutated = true;
      });
    } catch (e) {
      if (mounted) setState(() => _statusMsg = e.toString());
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

  @override
  Widget build(BuildContext context) {
    final variant = _asset.isArchivePendingRestore ? 'thumb_md' : 'original';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(_mutated);
        }
      },
      child: CupertinoPageScaffold(
        backgroundColor: CupertinoColors.black,
        navigationBar: CupertinoNavigationBar(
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
                style: const TextStyle(color: CupertinoColors.white, fontSize: 14, fontWeight: FontWeight.w600),
              ),
              if (_asset.displayTime.millisecondsSinceEpoch > 0)
                Text(
                  formatAssetTimestamp(_asset.displayTime),
                  style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 11),
                ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minSize: 28,
                onPressed: _renameAsset,
                child: const Icon(CupertinoIcons.pencil, color: CupertinoColors.white, size: 20),
              ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minSize: 28,
                onPressed: _deleteAsset,
                child: const Icon(CupertinoIcons.delete, color: IOSTheme.dangerRed, size: 20),
              ),
            ],
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: Hero(
                tag: 'asset-${_asset.id}',
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 4.0,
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
            if (_asset.isLivePhoto)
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
            if (_asset.isArchivePendingRestore)
              Positioned(
                left: 20,
                right: 20,
                bottom: 42,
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
            if (_statusMsg != null)
              Positioned(
                left: 20,
                right: 20,
                bottom: 18,
                child: Center(
                  child: IOSTheme.frostedPill(
                    child: Text(_statusMsg!, style: const TextStyle(color: CupertinoColors.systemYellow, fontSize: 12)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
