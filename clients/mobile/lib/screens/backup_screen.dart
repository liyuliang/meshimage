import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/media_metadata.dart';
import '../theme/ios_theme.dart';
import 'local_picker_screen.dart';

class BackupScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const BackupScreen({
    super.key,
    required this.api,
    required this.userId,
  });

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  String _status = '';
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _status = IOSTheme.tr('就绪', 'Ready');
  }

  Future<void> _runIncrementalBackup() async {
    setState(() {
      _running = true;
      _status = IOSTheme.tr('请求系统相册权限...', 'Requesting photo permission...');
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.isAuth) {
        setState(() => _status = IOSTheme.tr('未获得相册读取权限，请去系统设置授权', 'Photo permission denied'));
        return;
      }

      final paths = await PhotoManager.getAssetPathList(onlyAll: true);
      if (paths.isEmpty) {
        setState(() => _status = IOSTheme.tr('相册为空', 'No local photos found'));
        return;
      }

      final recentAssets = await paths.first.getAssetListPaged(page: 0, size: 50);
      var uploaded = 0;
      for (final entity in recentAssets) {
        final bytes = await entity.originBytes;
        if (bytes == null) continue;
        final filename = entity.title ?? 'asset_${entity.id}';
        final isScreenshot = filename.toLowerCase().contains('screenshot') ||
            (entity.relativePath?.toLowerCase().contains('screenshot') ?? false);
        final createdAt = await resolveAssetCreationTime(entity, bytes);
        await widget.api.uploadBytesAndCommit(
          userId: widget.userId,
          filename: filename,
          bytes: bytes,
          mediaType: entity.type == AssetType.video ? 'VIDEO' : 'IMAGE',
          isScreenshot: isScreenshot,
          capturedAt: createdAt,
          width: entity.width,
          height: entity.height,
          durationMs: entity.type == AssetType.video ? entity.duration * 1000 : 0,
        );
        uploaded++;
        if (mounted) {
          setState(() => _status = '${IOSTheme.tr('已备份', 'Backed up')} $uploaded / ${recentAssets.length}');
        }
      }
      if (mounted) {
        setState(() => _status = '${IOSTheme.tr('增量备份完成：共处理', 'Backup complete: processed')} $uploaded ${IOSTheme.tr('项', 'items')}');
      }
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('备份异常', 'Backup failed')}: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.8)),
        middle: Text(IOSTheme.tr('备份', 'Backup'), style: TextStyle(color: IOSTheme.textPrimary)),
      ),
      child: SafeArea(
        child: ListView(
          children: [
            CupertinoListSection.insetGrouped(
              backgroundColor: IOSTheme.bgBase,
              header: Text(IOSTheme.tr('备份', 'Backup'), style: TextStyle(color: IOSTheme.textDim)),
              children: [
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  title: Text(IOSTheme.tr('手动上传', 'Manual Upload'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(IOSTheme.tr('选择照片或视频', 'Pick photos or videos'), style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () {
                    Navigator.of(context).push(
                      CupertinoPageRoute(
                        builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                      ),
                    );
                  },
                ),
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  title: Text(IOSTheme.tr('增量备份', 'Auto Backup'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(_status, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                  trailing: _running
                      ? const CupertinoActivityIndicator()
                      : const Icon(CupertinoIcons.cloud_upload, color: IOSTheme.accentBlue),
                  onTap: _running ? null : _runIncrementalBackup,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
