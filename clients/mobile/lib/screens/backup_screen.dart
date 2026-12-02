import 'dart:typed_data';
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
      _status = IOSTheme.tr('请求相册与位置元信息权限...', 'Requesting permissions...');
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend(
        requestOption: const PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: RequestType.common,
            mediaLocation: true,
          ),
        ),
      );
      if (!perm.hasAccess) {
        setState(() => _status = IOSTheme.tr('未获得相册权限，请去系统设置授权', 'Photo permission denied'));
        return;
      }

      final paths = await PhotoManager.getAssetPathList(type: RequestType.common, onlyAll: true);
      if (paths.isEmpty) {
        setState(() => _status = IOSTheme.tr('本机相册为空', 'No local media found'));
        return;
      }

      final allAlbum = paths.first;
      final totalCount = await allAlbum.assetCountAsync;
      if (totalCount == 0) {
        setState(() => _status = IOSTheme.tr('本机相册为空', 'No local media found'));
        return;
      }

      const pageSize = 200;
      var uploaded = 0;
      for (var page = 0; page * pageSize < totalCount; page++) {
        final batch = await allAlbum.getAssetListPaged(page: page, size: pageSize);
        if (batch.isEmpty) break;
        for (final entity in batch) {
          Uint8List? bytes = await entity.originBytes;
          if (bytes == null) {
            final f = await entity.originFile;
            if (f != null) {
              bytes = await f.readAsBytes();
            }
          }
          if (bytes == null) continue;
          final filename = entity.title ?? (entity.type == AssetType.video ? 'video_${entity.id}.mp4' : 'asset_${entity.id}.jpg');
          final meta = await resolveAssetMetadata(entity, bytes);
          final isScreenshot = meta.albumGroup == 'screenshot' ||
              filename.toLowerCase().contains('screenshot') ||
              (entity.relativePath?.toLowerCase().contains('screenshot') ?? false);
          await widget.api.uploadBytesAndCommit(
            userId: widget.userId,
            filename: filename,
            bytes: bytes,
            mediaType: entity.type == AssetType.video ? 'VIDEO' : 'IMAGE',
            isScreenshot: isScreenshot,
            capturedAt: meta.capturedAt,
            width: meta.width,
            height: meta.height,
            durationMs: meta.durationMs,
            format: meta.format,
            mimeType: meta.mimeType,
            latitude: meta.latitude,
            longitude: meta.longitude,
            location: meta.location,
            exif: meta.exif,
            albumGroup: meta.albumGroup,
          );
          uploaded++;
          if (mounted) {
            setState(() => _status = '${IOSTheme.tr('已备份', 'Backed up')} $uploaded / $totalCount');
          }
        }
      }
      if (mounted) {
        setState(() => _status = '${IOSTheme.tr('全量增量备份完成：共处理', 'Backup complete: processed')} $uploaded ${IOSTheme.tr('项', 'items')}');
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
                  subtitle: Text(IOSTheme.tr('浏览本机全部图片与视频', 'Pick from all local photos & videos'), style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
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
