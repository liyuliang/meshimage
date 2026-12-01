import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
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
        _statusMsg = '已触发 OSS 1分钟极速解冻，状态：${updated.restoreStatus}';
      });
    } catch (e) {
      setState(() => _statusMsg = '解冻失败: $e');
    } finally {
      setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final variant = _asset.isArchivePendingRestore ? 'thumb_md' : 'original';
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: CupertinoColors.black.withOpacity(0.55),
        border: null,
        middle: Text(
          _asset.originalFilename,
          style: const TextStyle(color: CupertinoColors.white, fontSize: 15),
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
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.circle_grid_hex, color: CupertinoColors.white, size: 14),
                    SizedBox(width: 6),
                    Text('实况', style: TextStyle(color: CupertinoColors.white, fontSize: 12)),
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
                    const Text(
                      '原图已归档至低频/归档存储（当前展示高清预览图）',
                      style: TextStyle(color: CupertinoColors.white, fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    CupertinoButton.filled(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                      onPressed: _restoring ? null : _triggerRestore,
                      child: _restoring
                          ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                          : const Text('1 分钟极速解冻原图'),
                    ),
                    if (_statusMsg != null) ...[
                      const SizedBox(height: 8),
                      Text(_statusMsg!, style: const TextStyle(color: CupertinoColors.systemYellow, fontSize: 12)),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
