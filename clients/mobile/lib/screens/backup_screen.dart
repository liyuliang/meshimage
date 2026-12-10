import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/diagnostic_logger.dart';
import '../services/local_thumb_helper.dart';
import '../services/media_metadata.dart';
import '../services/transfer_manager.dart';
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
  bool _syncScreenshots = true;
  bool _syncDocuments = true;
  bool _syncIdCards = true;

  @override
  void initState() {
    super.initState();
    _status = IOSTheme.tr('就绪', 'Ready');
  }

  Future<void> _runIncrementalBackup() async {
    setState(() {
      _running = true;
      _status = IOSTheme.tr('请求相册权限...', 'Requesting permissions...');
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
        setState(() => _status = IOSTheme.tr('需要相册权限', 'Permission needed'));
        return;
      }

      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      if (paths.isEmpty) {
        setState(() => _status = IOSTheme.tr('暂无照片', 'No media'));
        return;
      }

      final allAlbum = paths.first;
      final totalCount = await allAlbum.assetCountAsync;
      if (totalCount == 0) {
        setState(() => _status = IOSTheme.tr('暂无照片', 'No media'));
        return;
      }

      final cloudHashes = <String>{};
      try {
        final synced = await widget.api.syncAlbums(userId: widget.userId);
        for (final a in synced) {
          if (a.primaryObjectHash.isNotEmpty) cloudHashes.add(a.primaryObjectHash);
        }
      } catch (_) {}

      const pageSize = 200;
      var queued = 0;
      var skipped = 0;
      for (var page = 0; page * pageSize < totalCount; page++) {
        final batch = await allAlbum.getAssetListPaged(page: page, size: pageSize);
        if (batch.isEmpty) break;
        for (final entity in batch) {
          final origFile = await entity.originFile;
          Uint8List? bytes = await entity.originBytes;
          if (bytes == null && origFile != null) {
            bytes = await origFile.readAsBytes();
          }
          if (bytes == null) continue;
          final hash = sha256.convert(bytes).toString();
          if (cloudHashes.contains(hash) || TransferManager.instance.hasQueuedOrRunningUpload(hash)) {
            skipped++;
            if (mounted) {
              setState(() => _status = '${IOSTheme.tr('已排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skipped')} $skipped / $totalCount');
            }
            continue;
          }
          cloudHashes.add(hash);
          final filename = entity.title ?? (entity.type == AssetType.video ? 'video_${entity.id}.mp4' : 'asset_${entity.id}.jpg');
          final meta = await resolveAssetMetadata(entity, bytes);
          final isScreenshot = meta.albumGroup == 'screenshot' ||
              filename.toLowerCase().contains('screenshot') ||
              (entity.relativePath?.toLowerCase().contains('screenshot') ?? false);
          if (!shouldIncludeInFullSync(
            albumGroup: meta.albumGroup,
            isScreenshot: isScreenshot,
            syncScreenshots: _syncScreenshots,
            syncDocuments: _syncDocuments,
            syncIdCards: _syncIdCards,
          )) {
            skipped++;
            if (mounted) {
              setState(() => _status = '${IOSTheme.tr('已排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skipped')} $skipped / $totalCount');
            }
            continue;
          }

          var effectiveGroup = meta.albumGroup;
          final effectiveExif = Map<String, dynamic>.from(meta.exif);
          if (entity.type == AssetType.image && effectiveGroup == 'camera') {
            final faces = await detectOsFaces(localPath: origFile?.path ?? '', bytes: bytes);
            if (faces > 0) {
              effectiveExif['face_count'] = faces;
              effectiveExif['has_person'] = true;
              effectiveGroup = 'people';
            }
          }

          final motionVideo = meta.isLivePhoto ? extractMotionVideoBytes(bytes) : null;
          DiagnosticLogger.instance.debug('backup.asset', 'Resolved asset metadata', extra: {
            'filename': filename,
            'media_type': entity.type == AssetType.video ? 'VIDEO' : 'IMAGE',
            'album_group': effectiveGroup,
            'format': meta.format,
            'mime_type': meta.mimeType,
            'is_live_photo': meta.isLivePhoto,
            'width': meta.width,
            'height': meta.height,
            if (effectiveExif['face_count'] != null) 'face_count': effectiveExif['face_count'],
            if (meta.capturedAt != null) 'captured_at': meta.capturedAt!.toIso8601String(),
            if (meta.latitude != null) 'lat': meta.latitude,
            if (meta.longitude != null) 'lng': meta.longitude,
            'relative_path': entity.relativePath ?? '',
          });
          final thumbs = await extractLocalThumbnails(entity);
          await TransferManager.instance.enqueueUpload(
            api: widget.api,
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
            exif: effectiveExif,
            albumGroup: effectiveGroup,
            localPath: origFile?.path ?? '',
            thumbBytes: thumbs.thumbSm,
            thumbMdBytes: thumbs.thumbMd,
            motionVideoBytes: motionVideo,
          );
          queued++;
          if (mounted) {
            setState(() => _status = '${IOSTheme.tr('已排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skipped')} $skipped / $totalCount');
          }
        }
      }
      if (mounted) {
        setState(() => _status = skipped > 0
            ? IOSTheme.tr('排队 $queued · 跳过 $skipped', 'Queued $queued · Skipped $skipped')
            : IOSTheme.tr('已排队 $queued', 'Queued $queued'));
      }
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('失败', 'Failed')}: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Widget _buildSyncOptionRow({
    required String label,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 13, color: IOSTheme.textPrimary)),
          CupertinoSwitch(
            value: value,
            activeColor: IOSTheme.accentBlue,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        leading: Text(
          IOSTheme.tr('备份', 'Backup'),
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
        ),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            IOSTheme.card(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IOSTheme.brandMark(size: 46, radius: 14),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              IOSTheme.tr('自动备份', 'Auto Backup'),
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              IOSTheme.tr('保留时间、地点与格式', 'Keeps time, GPS & format'),
                              style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: IOSTheme.bgBase,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: IOSTheme.border, width: 0.8),
                    ),
                    child: Text(_status, style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                  ),
                  const SizedBox(height: 12),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('同步截图', 'Sync Screenshots'),
                    value: _syncScreenshots,
                    onChanged: _running ? null : (v) => setState(() => _syncScreenshots = v),
                  ),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('同步文档类图片', 'Sync Documents'),
                    value: _syncDocuments,
                    onChanged: _running ? null : (v) => setState(() => _syncDocuments = v),
                  ),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('同步证件照', 'Sync ID Cards'),
                    value: _syncIdCards,
                    onChanged: _running ? null : (v) => setState(() => _syncIdCards = v),
                  ),
                  const SizedBox(height: 12),
                  IOSTheme.primaryGradientButton(
                    label: IOSTheme.tr('全部备份', 'Back Up All'),
                    icon: CupertinoIcons.cloud_upload,
                    busy: _running,
                    onPressed: _runIncrementalBackup,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            GestureDetector(
              onTap: () {
                Navigator.of(context).push(
                  CupertinoPageRoute(
                    builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                  ),
                );
              },
              child: IOSTheme.card(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: IOSTheme.accentBlue.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(CupertinoIcons.photo_fill_on_rectangle_fill, color: IOSTheme.accentBlue, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            IOSTheme.tr('自选上传', 'Pick & Upload'),
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            IOSTheme.tr('预览后选择上传', 'Preview & select'),
                            style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                          ),
                        ],
                      ),
                    ),
                    const CupertinoListTileChevron(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
