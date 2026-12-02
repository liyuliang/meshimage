import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../theme/ios_theme.dart';

String _formatFullTimestamp(String raw) {
  if (raw.isEmpty) return '-';
  final dt = DateTime.tryParse(raw);
  if (dt == null || dt.year < 1971) return '-';
  final l = dt.toLocal();
  final y = l.year.toString().padLeft(4, '0');
  final m = l.month.toString().padLeft(2, '0');
  final d = l.day.toString().padLeft(2, '0');
  final hh = l.hour.toString().padLeft(2, '0');
  final mm = l.minute.toString().padLeft(2, '0');
  final ss = l.second.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm:$ss';
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var val = bytes.toDouble();
  var idx = 0;
  while (val >= 1024 && idx < units.length - 1) {
    val /= 1024;
    idx++;
  }
  return '${idx == 0 ? val.toStringAsFixed(0) : val.toStringAsFixed(2)} ${units[idx]}';
}

String _formatDuration(int ms) {
  if (ms <= 0) return '-';
  final totalSec = (ms / 1000).round();
  final mins = totalSec ~/ 60;
  final secs = totalSec % 60;
  return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
}

/// Shows a concise iOS modal sheet displaying full file & media metadata.
Future<void> showAssetMetadataSheet(BuildContext context, MediaAsset asset) {
  final rows = <MapEntry<String, String>>[
    MapEntry(IOSTheme.tr('文件名', 'Filename'), asset.originalFilename.isNotEmpty ? asset.originalFilename : '-'),
    MapEntry(IOSTheme.tr('创建时间', 'Created'), _formatFullTimestamp(asset.capturedAt)),
    MapEntry(IOSTheme.tr('上传时间', 'Uploaded'), _formatFullTimestamp(asset.uploadedAt)),
    MapEntry(
      IOSTheme.tr('类型', 'Type'),
      [
        asset.mediaType.toUpperCase(),
        if (asset.mimeType.isNotEmpty) asset.mimeType,
        if (asset.isScreenshot) IOSTheme.tr('截屏', 'Screenshot'),
      ].join(' · '),
    ),
    if (asset.width > 0 && asset.height > 0)
      MapEntry(IOSTheme.tr('分辨率', 'Dimensions'), '${asset.width} × ${asset.height}'),
    if (asset.durationMs > 0)
      MapEntry(IOSTheme.tr('时长', 'Duration'), _formatDuration(asset.durationMs)),
    MapEntry(IOSTheme.tr('大小', 'Size'), _formatBytes(asset.sizeBytes)),
    MapEntry(IOSTheme.tr('存储层级', 'Storage Tier'), '${asset.storageTier} (${asset.restoreStatus})'),
    if (asset.deviceId.isNotEmpty)
      MapEntry(IOSTheme.tr('设备', 'Device'), asset.deviceId),
    if (asset.primaryObjectHash.isNotEmpty)
      MapEntry('SHA-256', asset.primaryObjectHash),
  ];

  return showCupertinoModalPopup<void>(
    context: context,
    builder: (sheetCtx) => Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(sheetCtx).size.height * 0.72),
      decoration: BoxDecoration(
        color: IOSTheme.bgPanel,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        border: Border(top: BorderSide(color: IOSTheme.border, width: 0.8)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: IOSTheme.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    IOSTheme.tr('详情', 'Info'),
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minSize: 28,
                    onPressed: () => Navigator.of(sheetCtx).pop(),
                    child: Text(IOSTheme.tr('关闭', 'Close'), style: const TextStyle(fontSize: 14)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final r in rows)
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.5)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 82,
                                child: Text(
                                  r.key,
                                  style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  r.value,
                                  textAlign: TextAlign.right,
                                  style: TextStyle(fontSize: 12, color: IOSTheme.textPrimary, fontWeight: FontWeight.w500),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
